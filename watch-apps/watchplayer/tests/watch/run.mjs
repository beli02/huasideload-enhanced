// Node automated tests for the watch-side bridge.js + companion.js.
// Each test copies the real watch source into a fresh temporary ESM directory and
// drives it with a fake Wear Engine messaging API — no watch or Bluetooth needed.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const commonDir = path.join(root, 'entry/src/main/js/default/common');

let currentEngine = null;
globalThis.requireModule = function () {
    return currentEngine;
};

function copyWatchSources(files) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'watch-companion-test-'));
    fs.writeFileSync(path.join(dir, 'package.json'), '{"type":"module"}');
    for (const name of files) {
        fs.copyFileSync(path.join(commonDir, name), path.join(dir, name));
    }
    return dir;
}

async function loadBridge(engine) {
    currentEngine = engine;
    globalThis.requireModule = function () {
        return currentEngine;
    };
    const dir = copyWatchSources(['bridge.js']);
    const mod = await import(pathToFileURL(path.join(dir, 'bridge.js')).href);
    return { bridge: mod.default, dir };
}

async function loadCompanion(engine) {
    currentEngine = engine;
    globalThis.requireModule = function () {
        return currentEngine;
    };
    const dir = copyWatchSources(['bridge.js', 'companion.js']);
    const mod = await import(pathToFileURL(path.join(dir, 'companion.js')).href);
    return { companion: mod.default, dir };
}

async function loadSpotifyView() {
    const dir = copyWatchSources(['spotifyView.js']);
    const mod = await import(pathToFileURL(path.join(dir, 'spotifyView.js')).href);
    return { view: mod.default, dir };
}

function makeEngine() {
    const state = {
        sent: [],
        listener: null,
        onSend: null,
        deliver(obj) {
            if (state.listener) {
                state.listener({ message: JSON.stringify(obj) });
            }
        }
    };
    const engine = {
        getWearEngineVersion(opts) {
            if (opts && opts.complete) {
                opts.complete('3.0.401');
            }
        },
        setPackageName() {},
        setFingerprint() {},
        subscribeMsg(opts) {
            state.listener = opts.success;
        },
        sendMsg(opts) {
            let msg = null;
            try {
                msg = JSON.parse(opts.message);
            } catch (e) {
                // ignore malformed test frame
            }
            state.sent.push({ message: msg, raw: opts.message, at: Date.now() });
            const action = state.onSend ? (state.onSend(msg, state, state.sent.length) || {}) : {};
            if (action.fail) {
                setTimeout(function () { if (opts.fail) opts.fail(); }, 0);
                return;
            }
            setTimeout(function () { if (opts.success) opts.success(); }, 0);
            if (action.respondWith) {
                const response = Object.assign({
                    v: 1,
                    svc: msg ? msg.svc : 'echo',
                    t: 'res',
                    sid: msg ? msg.sid : '',
                    id: msg ? msg.id : 0
                }, action.respondWith);
                setTimeout(function () { state.deliver(response); }, action.delay || 5);
            }
        }
    };
    return { engine, state };
}

function wait(ms) {
    return new Promise(resolve => setTimeout(resolve, ms));
}

async function waitFor(condition, timeoutMs = 1500, label = 'condition') {
    const start = Date.now();
    while (!condition()) {
        if (Date.now() - start > timeoutMs) {
            throw new Error('Timed out waiting for ' + label);
        }
        await wait(5);
    }
}

function startCompanion(companion, timeoutMs = 3000) {
    return new Promise((resolve, reject) => {
        let settled = false;
        const timer = setTimeout(() => {
            if (!settled) {
                settled = true;
                reject(new Error('companion.start timed out'));
            }
        }, timeoutMs);
        companion.start(problem => {
            if (!problem && !settled) {
                settled = true;
                clearTimeout(timer);
                resolve();
            }
        });
    });
}

function frameOf(sent, index) {
    return sent[index].message;
}

const tests = [];
function test(name, fn) {
    tests.push({ name, fn });
}

// ---------------------------------------------------------------------------

test('bridge bounds its pre-start queue to 8', async () => {
    const { engine, state } = makeEngine();
    const { bridge, dir } = await loadBridge(engine);
    try {
        const results = [];
        for (let i = 0; i < 9; i++) {
            bridge.send({ t: 'hello', i }, ok => results.push(ok));
        }
        await wait(10);
        assert.equal(state.sent.length, 0);
        assert.deepEqual(results, [false], 'nine queued sends: only the ninth is rejected immediately');
        await new Promise(resolve => bridge.start(problem => { if (!problem) resolve(); }));
        await waitFor(() => state.sent.length === 8 && results.length === 9, 500, 'queued sends flushed');
        assert.equal(state.sent.length, 8);
        assert.deepEqual(results.slice(1).sort(), [true, true, true, true, true, true, true, true]);
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('ping round trip, framing, counters and stale responses', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m, n: 123 } } });
        await startCompanion(companion);
        const sid = companion.openSession();
        const result = await new Promise(resolve => {
            companion.request('echo', 'ping', { m: 'hello watch' }, resolve, { budget: 4000 });
        });
        assert.equal(result.ok, 1);
        assert.equal(result.e, '');
        assert.equal(result.d.m, 'hello watch');
        assert.equal(result.d.n, 123);
        assert.equal(state.sent.length, 1);
        const frame = frameOf(state.sent, 0);
        assert.equal(frame.v, 1);
        assert.equal(frame.svc, 'echo');
        assert.equal(frame.t, 'req');
        assert.equal(frame.sid, sid);
        assert.equal(frame.op, 'ping');
        assert.equal(frame.dl, 3000);
        assert.equal(frame.cid, undefined);
        assert.ok(companion.utf8Length(state.sent[0].raw) <= 1000);
        const status = companion.status();
        assert.equal(status.linked, true);
        assert.equal(status.pending, 0);
        assert.equal(status.queued, 0);
        assert.ok(status.sent > 0 && status.received > 0);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('exact 1000-byte payload accepted; 1001 bytes and multibyte over-limit rejected locally', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: 'ok' } } });
        await startCompanion(companion);
        const sid = companion.openSession();
        const base = JSON.stringify({ v: 1, svc: 'echo', t: 'req', sid, id: 1, dl: 5000, op: 'ping', a: { m: '' } });
        const exactText = 'a'.repeat(1000 - base.length);
        const result = await new Promise(resolve => {
            companion.request('echo', 'ping', { m: exactText }, resolve);
        });
        assert.equal(result.ok, 1);
        assert.equal(state.sent.length, 1);
        assert.equal(companion.utf8Length(state.sent[0].raw), 1000);

        const overResult = await new Promise(resolve => {
            companion.request('echo', 'ping', { m: exactText + 'a' }, resolve);
        });
        assert.equal(overResult.e, 'too_big');
        assert.equal(state.sent.length, 1, 'oversized request never reaches the bridge');

        let big = '';
        for (let i = 0; i < 400; i++) {
            big += '\u20ac';
        }
        assert.equal(companion.utf8Length(big), 1200);
        const multibyte = await new Promise(resolve => {
            companion.request('echo', 'ping', { m: big }, resolve);
        });
        assert.equal(multibyte.e, 'too_big');
        assert.equal(state.sent.length, 1);
        assert.equal(companion.utf8Length('a\u20ac\ud83d\ude00'), 8);
        assert.equal(companion.utf8Length('\ud800'), -1);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('incoming oversized/mismatched responses are rejected or ignored safely', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        const sid = companion.openSession();
        let calls = 0;
        let resolveResult;
        const resultPromise = new Promise(resolve => { resolveResult = resolve; });
        const id = companion.request('echo', 'ping', { m: 'x' }, res => {
            calls += 1;
            resolveResult(res);
        }, { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        const sentId = frameOf(state.sent, 0).id;
        assert.equal(id, sentId);
        // Wrong id and wrong sid are ignored, including a late timeout-looking response.
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid, id: sentId + 1, ok: 1, d: { m: 'late' } });
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: 'other', id: sentId, ok: 1, d: { m: 'wrong' } });
        await wait(20);
        assert.equal(calls, 0);
        // Oversized response for the active id becomes too_big.
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid, id: sentId, ok: 1, d: { m: 'x'.repeat(1200) } });
        const result = await resultPromise;
        assert.equal(calls, 1);
        assert.equal(result.e, 'too_big');
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('command supersedes an in-flight read and is sent before queued reads', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({}); // tests deliver responses manually
        await startCompanion(companion);
        companion.openSession();

        const events = [];
        companion.request('echo', 'read1', { i: 1 }, r => events.push(['read1', r.ok, r.e]), { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        assert.equal(frameOf(state.sent, 0).op, 'read1');

        companion.request('echo', 'read2', { i: 2 }, r => events.push(['read2', r.ok, r.e]), { budget: 4000 });
        await wait(15);
        assert.equal(state.sent.length, 1, 'second read waits behind the in-flight one');

        const cmdId = companion.command('echo', 'write', { v: 1 }, r => events.push(['cmd', r.ok, r.e]), { budget: 4000 });
        assert.ok(cmdId);
        await wait(15);
        // read1 was canceled, command is in flight immediately, read2 stays queued.
        assert.equal(state.sent.length, 2);
        assert.equal(frameOf(state.sent, 1).op, 'write');
        assert.ok(frameOf(state.sent, 1).cid, 'command carries a cid');
        assert.deepEqual(events, [['read1', 0, 'canceled']]);

        const cmdFrame = frameOf(state.sent, 1);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: cmdFrame.sid, id: cmdFrame.id, ok: 1, d: { done: 1 } });
        await waitFor(() => state.sent.length === 3, 500, 'queued read2 sent after command reply');
        assert.equal(frameOf(state.sent, 2).op, 'read2');
        const read2Frame = frameOf(state.sent, 2);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: read2Frame.sid, id: read2Frame.id, ok: 1, d: { m: 'r2' } });
        await waitFor(() => events.length === 3);
        assert.deepEqual(events[1], ['cmd', 1, '']);
        assert.deepEqual(events[2], ['read2', 1, '']);
        assert.equal(companion.status().pending, 0);
        assert.equal(companion.status().queued, 0);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('bounded queue returns busy, prioritizes commands and evicts lower-priority queued reads', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        companion.openSession();

        const events = [];
        // active command blocks the transport while we inspect the queue ordering
        companion.command('echo', 'hold', {}, r => events.push(['hold', r.ok]), { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        companion.request('echo', 'readA', {}, r => events.push(['readA', r.ok, r.e]), { budget: 4000, priority: 1 });
        companion.request('echo', 'pollB', {}, r => events.push(['pollB', r.ok, r.e]), { budget: 4000, priority: 0 });
        companion.command('echo', 'cmd2', {}, r => events.push(['cmd2', r.ok]), { budget: 4000 });
        // 1 active + 3 queued = full; a new read gets busy and is not queued.
        const busy = await new Promise(resolve => {
            companion.request('echo', 'readC', {}, resolve, { budget: 4000 });
        });
        assert.equal(busy.e, 'busy');
        // A new command evicts the lowest-priority queued entry (pollB).
        companion.command('echo', 'cmd3', {}, r => events.push(['cmd3', r.ok]), { budget: 4000 });
        await waitFor(() => events.some(e => e[0] === 'pollB' && e[2] === 'canceled'));

        const holdFrame = frameOf(state.sent, 0);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: holdFrame.sid, id: holdFrame.id, ok: 1, d: {} });
        await waitFor(() => state.sent.length === 2, 500, 'queued cmd2 sent next');
        assert.equal(frameOf(state.sent, 1).op, 'cmd2');
        const cmd2Frame = frameOf(state.sent, 1);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: cmd2Frame.sid, id: cmd2Frame.id, ok: 1, d: {} });
        await waitFor(() => state.sent.length === 3, 500, 'cmd3 sent before reads');
        assert.equal(frameOf(state.sent, 2).op, 'cmd3');
        const cmd3Frame = frameOf(state.sent, 2);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: cmd3Frame.sid, id: cmd3Frame.id, ok: 1, d: {} });
        await waitFor(() => state.sent.length === 4, 500, 'readA sent last');
        assert.equal(frameOf(state.sent, 3).op, 'readA');
        const readAFrame = frameOf(state.sent, 3);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: readAFrame.sid, id: readAFrame.id, ok: 1, d: {} });
        await waitFor(() => events.length === 5);
        assert.deepEqual(events.filter(e => e[0] === 'readA')[0], ['readA', 1, '']);
        assert.deepEqual(events.filter(e => e[0] === 'cmd2')[0], ['cmd2', 1]);
        assert.deepEqual(events.filter(e => e[0] === 'cmd3')[0], ['cmd3', 1]);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('cancel() cancels active/queued requests once and ignores late replies', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        companion.openSession();
        const activeEvents = [];
        let queuedEvents = [];
        const id1 = companion.request('echo', 'read', { i: 1 }, r => activeEvents.push(r), { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        const id2 = companion.request('echo', 'read', { i: 2 }, r => queuedEvents.push(r), { budget: 4000 });
        assert.equal(companion.cancel(id2), true);
        assert.equal(queuedEvents.length, 1);
        assert.equal(queuedEvents[0].e, 'canceled');
        assert.equal(companion.cancel(id1), true);
        assert.equal(activeEvents.length, 1);
        assert.equal(activeEvents[0].e, 'canceled');
        assert.equal(companion.cancel(999999), false);
        const stale = frameOf(state.sent, 0);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: stale.sid, id: stale.id, ok: 1, d: { m: 'late' } });
        await wait(20);
        assert.equal(activeEvents.length, 1);
        assert.equal(state.sent.length, 1, 'no queued request was started after cancel');

        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m } } });
        const next = await new Promise(resolve => companion.request('echo', 'ping', { m: 'after' }, resolve, { budget: 4000 }));
        assert.equal(next.ok, 1);
        assert.equal(next.d.m, 'after');
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('failed sends retry once with backoff (same cid) then fail boundedly', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        let failuresLeft = 1;
        state.onSend = (msg, st, count) => {
            if (failuresLeft > 0) {
                failuresLeft -= 1;
                return { fail: true };
            }
            return { respondWith: { ok: 1, d: { m: 'recovered' } } };
        };
        await startCompanion(companion);
        companion.openSession();

        const result = await new Promise(resolve => {
            companion.command('echo', 'mutate', { v: 1 }, resolve, { budget: 4000 });
        });
        assert.equal(result.ok, 1);
        assert.equal(result.d.m, 'recovered');
        assert.equal(state.sent.length, 2, 'one retry attempted');
        assert.equal(frameOf(state.sent, 0).cid, frameOf(state.sent, 1).cid, 'retry reuses the same command id');
        assert.notEqual(frameOf(state.sent, 0).id, frameOf(state.sent, 1).id, 'retry uses a fresh wire request id');
        const gap = state.sent[1].at - state.sent[0].at;
        assert.ok(gap >= 200, 'retry waited for backoff, gap=' + gap);

        state.onSend = () => ({ fail: true });
        const startCount = state.sent.length;
        const failed = await new Promise(resolve => {
            companion.request('echo', 'read', {}, resolve, { budget: 4000 });
        });
        assert.equal(failed.e, 'send');
        assert.equal(state.sent.length, startCount + 2, 'at most one retry even when sends keep failing');
        assert.equal(companion.status().linked, false);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('local timeout fires once, late response is ignored, next request recovers', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        companion.openSession();
        let calls = 0;
        let firstResult = null;
        const started = Date.now();
        const result = await new Promise(resolve => {
            companion.request('echo', 'slow', { ms: 3000 }, r => {
                calls += 1;
                firstResult = r;
                resolve(r);
            }, { budget: 2000 });
        });
        const elapsed = Date.now() - started;
        assert.equal(result.e, 'timeout');
        assert.ok(elapsed >= 1900 && elapsed < 2600, 'timeout near budget: ' + elapsed);
        assert.equal(companion.status().linked, false);
        const sentFrame = frameOf(state.sent, 0);
        // Late response for the timed-out request is ignored.
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: sentFrame.sid, id: sentFrame.id, ok: 1, d: { m: 'late' } });
        await wait(20);
        assert.equal(calls, 1, 'late response does not fire the callback again');
        assert.equal(firstResult.e, 'timeout');

        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m } } });
        const next = await new Promise(resolve => companion.request('echo', 'ping', { m: 'again' }, resolve, { budget: 2000 }));
        assert.equal(next.ok, 1);
        assert.equal(next.d.m, 'again');
        assert.equal(companion.status().linked, true);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('queued request expires on its own deadline while active request is still running', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        companion.openSession();
        let activeResult = null;
        const active = companion.request('echo', 'hold', {}, r => { activeResult = r; }, { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        const queued = await new Promise(resolve => {
            companion.request('echo', 'queued', {}, resolve, { budget: 2000 });
        });
        assert.equal(queued.e, 'timeout');
        assert.equal(activeResult, null, 'active request is still pending');
        assert.equal(state.sent.length, 1, 'expired queued request was never sent');
        const frame = frameOf(state.sent, 0);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: frame.sid, id: frame.id, ok: 1, d: {} });
        await waitFor(() => activeResult !== null, 500, 'active completion');
        assert.equal(activeResult.ok, 1);
        assert.equal(companion.cancel(active), false, 'completed request is no longer cancelable');
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('hide/show cancels pending work, stops poll timers and rotates the page session', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = () => ({});
        await startCompanion(companion);
        const oldSid = companion.openSession();
        const events = [];
        companion.request('echo', 'read', {}, r => events.push(['read', r.e]), { budget: 4000 });
        companion.request('echo', 'queued', {}, r => events.push(['queued', r.e]), { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        let polled = false;
        companion.pollAfter(1000, () => { polled = true; });
        companion.onHide();
        assert.equal(events.length, 2);
        assert.equal(events[0][1], 'canceled');
        assert.equal(events[1][1], 'canceled');
        assert.equal(companion.status().pending, 0);
        assert.equal(companion.status().queued, 0);
        const hiddenSid = companion.status().sid;
        assert.notEqual(hiddenSid, oldSid, 'hide invalidates the old page session');

        await wait(1100);
        assert.equal(polled, false);
        assert.equal(state.sent.length, 1, 'no requests are sent while hidden');
        // A late response for the old session is ignored.
        const firstFrame = frameOf(state.sent, 0);
        state.deliver({ v: 1, svc: 'echo', t: 'res', sid: oldSid, id: firstFrame.id, ok: 1, d: {} });

        companion.onShow();
        const newSid = companion.status().sid;
        assert.equal(newSid, hiddenSid, 'onShow resumes with the fresh page session');
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m } } });
        const result = await new Promise(resolve => {
            companion.request('echo', 'ping', { m: 'shown' }, resolve, { budget: 4000 });
        });
        assert.equal(result.ok, 1);
        assert.equal(state.sent.length, 2);
        assert.equal(frameOf(state.sent, 1).sid, newSid);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('adaptive pollAfter schedules one poll only when visible, linked and idle', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: 'pong' } } });
        await startCompanion(companion);
        companion.openSession();
        let polls = 0;
        companion.pollAfter(1000, () => { polls += 1; });
        await wait(600);
        assert.equal(polls, 0);
        await wait(600);
        assert.equal(polls, 1);
        // nx=0 clears any scheduled poll; pollAfter is clamped to at least 1000 ms.
        companion.pollAfter(0, () => { polls += 1; });
        await wait(1100);
        assert.equal(polls, 1);
        companion.pollAfter(100, () => { polls += 1; });
        await wait(600);
        assert.equal(polls, 1, 'delay below minimum is clamped, not fired early');
        await wait(600);
        assert.equal(polls, 2);
        // A pending/queued request suppresses polling.
        state.onSend = () => ({});
        companion.request('echo', 'hold', {}, () => {}, { budget: 4000 });
        await waitFor(() => state.sent.length === 1);
        companion.pollAfter(1000, () => { polls += 1; });
        await wait(1100);
        assert.equal(polls, 2);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('bridge start failure resets and retries with bounded backoff, link status updates', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    try {
        let first = true;
        globalThis.requireModule = function () {
            if (first) {
                first = false;
                return null; // no messaging API: fatal start failure
            }
            return engine;
        };
        const statuses = [];
        companion.onStatus(linked => statuses.push(linked));
        const reports = [];
        const startedAt = Date.now();
        await new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('retry did not recover')), 3000);
            companion.start(problem => {
                reports.push(problem);
                if (!problem) {
                    clearTimeout(timer);
                    resolve();
                }
            });
        });
        const elapsed = Date.now() - startedAt;
        assert.ok(reports.includes('no messaging API'), 'initial failure reported');
        assert.ok(elapsed >= 650, 'retry used backoff before second attempt: ' + elapsed);
        assert.equal(companion.status().linked, true);
        assert.ok(statuses.includes(true));
        companion.openSession();
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m } } });
        const result = await new Promise(resolve => companion.request('echo', 'ping', { m: 'retry' }, resolve));
        assert.equal(result.ok, 1);
        assert.equal(result.d.m, 'retry');
    } finally {
        globalThis.requireModule = function () {
            return currentEngine;
        };
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

// ---------------------------------------------------------------------------
// Spotify view logic + simulated WatchPlayer flow (no device)

test('Spotify view maps snapshots, disallows, states and local progress interpolation', async () => {
    const { view, dir } = await loadSpotifyView();
    try {
        assert.equal(view.formatTime(0), '0:00');
        assert.equal(view.formatTime(65_000), '1:05');
        assert.equal(view.formatTime(3_665_000), '1:01:05');
        assert.equal(view.truncateText('abcdefghij', 6), 'abc...');
        // Does not split a surrogate pair.
        const emoji = 'ab\ud83d\ude00cdef';
        const cut = view.truncateText(emoji, 5);
        assert.ok(!/[\ud800-\udbff]$/.test(cut), 'must not end with a high surrogate');

        const snapshot = {
            p: 1, ti: 'Song title', ar: 'Artist A, Artist B', du: 213_000, po: 42_000,
            vo: 55, dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 1, x: 4, st: 0, nx: 10_000
        };
        const ready = view.snapshotView(snapshot, 1_000_000);
        assert.equal(ready.mode, 'ready');
        assert.equal(ready.showPlayer, true);
        assert.equal(ready.playing, true);
        assert.equal(ready.playLabel, 'Pause');
        assert.equal(ready.playDisabled, false);
        assert.equal(ready.nextDisabled, true);
        assert.equal(ready.prevDisabled, false);
        assert.equal(ready.likeLabel, 'Liked');
        assert.equal(ready.likeOn, 0);
        assert.equal(ready.elapsedText, '0:42');
        assert.equal(ready.durationText, '3:33');

        const paused = view.snapshotView(Object.assign({}, snapshot, { p: 0, x: 0 }), 1_000_000);
        assert.equal(paused.playLabel, 'Resume');
        assert.equal(paused.playDisabled, false);
        assert.equal(paused.statusText, 'Paused');
        const pausedDisallowed = view.snapshotView(Object.assign({}, snapshot, { p: 0, x: 2 }), 1_000_000);
        assert.equal(pausedDisallowed.playDisabled, true);
        assertEqualsNumber(view.interpolate(paused, 1_100_000).elapsedMs, 42_000);
        // Local interpolation advances while playing and clamps at duration.
        assertEqualsNumber(view.interpolate(ready, 1_005_000).elapsedMs, 47_000);
        assertEqualsNumber(view.interpolate(ready, 1_500_000).elapsedMs, 213_000);
        assertEqualsNumber(view.interpolate(ready, 1_500_000).progressWidth, view.PROGRESS_WIDTH);

        const stale = view.snapshotView(Object.assign({}, snapshot, { st: 1, nx: 5_000 }), 1_000_000);
        assert.equal(stale.statusText, 'Stale');
        assert.equal(stale.hintText, 'Stale · retrying');

        const noDevice = view.snapshotView({ p: 0, ti: '', ar: '', du: 0, po: 0, vo: -1, dv: '', xp: 0, av: 0, no: 1, ad: 0, lk: -1, x: 0, st: 0, nx: 0 }, 1_000);
        assert.equal(noDevice.mode, 'nodevice');
        assert.equal(noDevice.stateTitle, 'Open Spotify on a device');
        const ad = view.snapshotView({ p: 1, av: 1, no: 1, ad: 1, nx: 0 }, 1_000);
        assert.equal(ad.mode, 'ad');
        assert.equal(ad.stateTitle, 'Advertisement');
        const empty = view.snapshotView({ p: 0, av: 1, no: 1, ad: 0, nx: 0 }, 1_000);
        assert.equal(empty.mode, 'empty');
        assert.equal(empty.stateTitle, 'Nothing playing');

        assert.equal(view.errorView('auth').stateTitle, 'Not signed in');
        assert.equal(view.errorView('reauth').stateTitle, 'Sign in again');
        assert.equal(view.errorView('denied').stateTitle, 'Not allowed');
        assert.equal(view.errorView('unverified').stateTitle, 'Verify app');
        assert.equal(view.errorView('disabled').stateTitle, 'Spotify is off');
        assert.equal(view.errorView('premium').stateTitle, 'Premium needed');
        assert.equal(view.errorView('quota').stateTitle, 'Spotify limit');
        assert.equal(view.errorView('rate').mode, 'error');
        assert.equal(view.errorView('nodevice').mode, 'nodevice');
        assert.equal(view.errorView('nodevice').stateTitle, 'Open Spotify on a device');
        assert.equal(view.errorView('timeout').mode, 'offline');
        assert.notEqual(view.errorView('timeout').stateTitle, view.errorView('nodevice').stateTitle);
        assert.equal(view.errorView('send').mode, 'offline');
        assert.equal(view.errorView('net').mode, 'offline');
        assert.equal(view.errorView('api').stateTitle, 'Spotify error');
        assert.equal(view.trackLabel('Very long track name for the watch', 'Artist'), 'Very long track name for ... - Artist');
        assert.equal(view.pageHasMore({ mr: 1 }), true);
        assert.equal(view.pageItems({ it: [1, 2, 3, 4, 5, 6, 7, 8, 9] }).length, 8);
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('Spotify watch flow: enter, adaptive poll schedule, command cid, error and playlist mapping', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    const { view: viewLib, dir: viewDir } = await loadSpotifyView();
    try {
        state.onSend = msg => ({ respondWith: { ok: 1, d: { m: msg.a.m } } });
        await startCompanion(companion);
        companion.openSession();

        // Immediate enter returns a snapshot with nx=1000.
        const snapshot = {
            p: 1, ti: 'Song', ar: 'Artist', du: 200_000, po: 10_000, vo: 50,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 0, x: 0, st: 0, nx: 1000
        };
        state.onSend = msg => {
            if (msg.svc === 'sp' && msg.op === 'enter') {
                return { respondWith: { ok: 1, d: snapshot } };
            }
            if (msg.svc === 'sp' && msg.op === 'poll') {
                return { respondWith: { ok: 1, d: Object.assign({}, snapshot, { po: 11_000, nx: 0 }) } };
            }
            if (msg.svc === 'sp' && msg.op === 'pause') {
                return { respondWith: { ok: 1, d: Object.assign({}, snapshot, { p: 0, nx: 0 }) } };
            }
            if (msg.svc === 'sp' && msg.op === 'auth') {
                return { respondWith: { ok: 0, e: 'auth' } };
            }
            if (msg.svc === 'sp' && msg.op === 'pls') {
                return { respondWith: { ok: 1, d: { it: [{ i: 'pl1', n: 'Road Trip' }, { i: 'pl2', n: 'Focus' }], mr: 1, off: 0 } } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };

        const entered = await new Promise(resolve => companion.request('sp', 'enter', {}, resolve, { budget: 6000 }));
        assert.equal(entered.ok, 1);
        const enterFrame = frameOf(state.sent, 0);
        assert.equal(enterFrame.svc, 'sp');
        assert.equal(enterFrame.op, 'enter');
        assert.equal(enterFrame.dl, 5000);
        assert.equal(enterFrame.cid, undefined);
        const enteredView = viewLib.snapshotView(entered.d, 1000);
        assert.equal(enteredView.mode, 'ready');
        assert.equal(enteredView.playing, true);

        // Poll only when scheduled from nx; the poll response nx=0 stops further polling.
        let polled = false;
        companion.pollAfter(enteredView.nx, () => {
            polled = true;
            companion.request('sp', 'poll', {}, () => {}, { budget: 6000, priority: 0 });
        });
        await waitFor(() => polled && state.sent.length === 2, 1500, 'adaptive poll');
        const pollFrame = frameOf(state.sent, 1);
        assert.equal(pollFrame.op, 'poll');
        assert.equal(pollFrame.dl, 5000);
        await wait(1100);
        assert.equal(state.sent.length, 2, 'nx=0 must stop automatic polling');

        // Mutating command carries cid and keeps budget dl=7000.
        const pausing = await new Promise(resolve => companion.command('sp', 'pause', {}, resolve, { budget: 8000 }));
        assert.equal(pausing.ok, 1);
        const pauseFrame = frameOf(state.sent, 2);
        assert.equal(pauseFrame.op, 'pause');
        assert.equal(pauseFrame.dl, 7000);
        assert.ok(pauseFrame.cid, 'mutating command has cid');
        assert.equal(pausing.d.p, 0);

        // Unauthorized error maps to the watch state panel.
        const authErr = await new Promise(resolve => companion.request('sp', 'auth', {}, resolve, { budget: 6000 }));
        assert.equal(authErr.ok, 0);
        assert.equal(authErr.e, 'auth');
        assert.equal(viewLib.errorView(authErr.e).stateTitle, 'Not signed in');

        // Playlist page mapping uses bounded items and paging flag.
        const pls = await new Promise(resolve => companion.request('sp', 'pls', { off: 0 }, resolve, { budget: 6000 }));
        assert.equal(pls.ok, 1);
        const rows = viewLib.pageItems(pls.d);
        assert.equal(rows.length, 2);
        assert.equal(rows[0].n, 'Road Trip');
        assert.equal(viewLib.pageHasMore(pls.d), true);
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
        fs.rmSync(viewDir, { recursive: true, force: true });
    }
});

test('Spotify playlist browsing and playpl flow handle editorial 404 separately', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    const { view: viewLib, dir: viewDir } = await loadSpotifyView();
    try {
        state.onSend = () => ({ respondWith: { ok: 1, d: { m: 'ready' } } });
        await startCompanion(companion);
        companion.openSession();
        const snapshot = {
            p: 1, ti: 'Playlist Track', ar: 'Artist', du: 180_000, po: 0, vo: 50,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 0, x: 0, st: 0, nx: 10_000
        };
        state.onSend = msg => {
            if (msg.svc === 'sp' && msg.op === 'pls') {
                return { respondWith: { ok: 1, d: {
                    it: [{ i: 'pl1', n: 'Road Trip' }, { i: 'ed1', n: 'Editorial Mix' }],
                    mr: 1, off: msg.a.off || 0
                } } };
            }
            if (msg.svc === 'sp' && msg.op === 'pli') {
                if (msg.a.id === 'ed1') {
                    return { respondWith: { ok: 0, e: 'api' } };
                }
                return { respondWith: { ok: 1, d: {
                    it: [
                        { i: 't1', n: 'First Song', a: 'Artist A' },
                        { i: '', n: 'Unavailable', a: '' }
                    ],
                    mr: 0, off: msg.a.off || 0
                } } };
            }
            if (msg.svc === 'sp' && msg.op === 'playpl') {
                return { respondWith: { ok: 1, d: snapshot } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };

        const pls = await new Promise(resolve => companion.request('sp', 'pls', { off: 0 }, resolve, { budget: 6000 }));
        assert.equal(pls.ok, 1);
        const plsFrame = frameOf(state.sent, 0);
        assert.equal(plsFrame.op, 'pls');
        assert.equal(plsFrame.dl, 5000);
        assert.deepEqual(plsFrame.a, { off: 0 });
        assert.equal(viewLib.pageItems(pls.d).length, 2);
        assert.equal(viewLib.pageHasMore(pls.d), true);

        const pli = await new Promise(resolve => companion.request('sp', 'pli', { id: 'pl1', off: 0 }, resolve, { budget: 6000 }));
        assert.equal(pli.ok, 1);
        const rows = viewLib.pageItems(pli.d);
        assert.equal(rows.length, 2);
        assert.equal(viewLib.trackLabel(rows[0].n, rows[0].a), 'First Song - Artist A');
        assert.equal(viewLib.trackLabel(rows[1].n, rows[1].a), 'Unavailable');
        const pliFrame = frameOf(state.sent, 1);
        assert.equal(pliFrame.op, 'pli');
        assert.deepEqual(pliFrame.a, { id: 'pl1', off: 0 });

        // Editorial playlist items 404: browsing shows an API error, but playback stays independent.
        const editorial = await new Promise(resolve => companion.request('sp', 'pli', { id: 'ed1', off: 0 }, resolve, { budget: 6000 }));
        assert.equal(editorial.ok, 0);
        assert.equal(editorial.e, 'api');
        assert.equal(viewLib.errorView(editorial.e).stateTitle, 'Spotify error');

        const played = await new Promise(resolve => companion.command('sp', 'playpl', { u: 'spotify:playlist:pl1', off: 3 }, resolve, { budget: 8000 }));
        assert.equal(played.ok, 1);
        const playFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(playFrame.op, 'playpl');
        assert.equal(playFrame.dl, 7000);
        assert.ok(playFrame.cid);
        assert.deepEqual(playFrame.a, { u: 'spotify:playlist:pl1', off: 3 });
        assert.equal(viewLib.snapshotView(played.d, 1000).mode, 'ready');
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
        fs.rmSync(viewDir, { recursive: true, force: true });
    }
});

test('Lite viewport: all portrait pages use 408x480 with safe 376px content edges', async () => {
    const pagesDir = path.join(root, 'entry/src/main/js/default/pages');
    const walk = dir => fs.readdirSync(dir, { withFileTypes: true }).flatMap(entry => {
        const p = path.join(dir, entry.name);
        return entry.isDirectory() ? walk(p) : [p];
    });
    const files = walk(pagesDir).filter(f => f.endsWith('.css'));
    assert.ok(files.length >= 5, 'expected Now Playing, devices and playlist screens');
    for (const file of files) {
        const css = fs.readFileSync(file, 'utf8');
        assert.ok(!css.includes('%'), path.basename(file) + ' must not use percentage layout');
        const blocks = css.matchAll(/([^{}]+)\{([^{}]*)\}/g);
        let hasViewport = false;
        for (const match of blocks) {
            const selector = match[1].trim().split(/\s+/).pop();
            const body = match[2];
            const widths = [...body.matchAll(/width:\s*(\d+)px/g)].map(m => Number(m[1]));
            const heights = [...body.matchAll(/height:\s*(\d+)px/g)].map(m => Number(m[1]));
            if (selector === '.page' || selector === '.container') {
                hasViewport = true;
                assert.deepEqual(widths, [408], path.basename(file) + ' viewport width');
                assert.deepEqual(heights, [480], path.basename(file) + ' viewport height');
            } else {
                for (const w of widths) {
                    assert.ok(w <= 376, path.basename(file) + ' width ' + w + ' exceeds 376px safe content');
                }
                for (const h of heights) {
                    assert.ok(h <= 480, path.basename(file) + ' height ' + h + ' exceeds viewport');
                }
            }
        }
        assert.ok(hasViewport, path.basename(file) + ' must declare a 408x480 .page/.container');
    }
});

test('Spotify 1.0.5 flow: no-active state, device list filtering, selected device_id commands', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    const { view: viewLib, dir: viewDir } = await loadSpotifyView();
    try {
        state.onSend = () => ({ respondWith: { ok: 1, d: {} } });
        await startCompanion(companion);
        companion.openSession();
        const idle = { p: 0, ti: '', ar: '', du: 0, po: 0, vo: -1, dv: '', xp: 0, av: 0, no: 1, ad: 0, lk: -1, x: 0, st: 0, nx: 0 };
        const playing = {
            p: 1, ti: 'Song', ar: 'Artist', du: 200_000, po: 5000, vo: 50,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 0, x: 0, st: 0, nx: 10_000
        };
        state.onSend = msg => {
            if (msg.op === 'enter') {
                return { respondWith: { ok: 1, d: idle } };
            }
            if (msg.op === 'devices') {
                return { respondWith: { ok: 1, d: { ds: [
                    { i: 'restricted1', n: 'Restricted speaker', t: 'Speaker', a: 0, r: 1 },
                    { i: 'dev1', n: 'iPhone', t: 'Smartphone', a: 1, r: 0 }
                ], mr: 0 } } };
            }
            if (msg.op === 'play') {
                return { respondWith: { ok: 1, d: playing } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };

        const enter = await new Promise(resolve => companion.request('sp', 'enter', {}, resolve, { budget: 6000 }));
        const idleView = viewLib.snapshotView(enter.d, 1000);
        assert.equal(idleView.mode, 'nodevice');
        assert.equal(idleView.stateTitle, 'Open Spotify on a device');
        assert.equal(viewLib.errorView('timeout').mode, 'offline');

        const devices = await new Promise(resolve => companion.request('sp', 'devices', {}, resolve, { budget: 6000 }));
        const controllable = viewLib.controllableDevices(devices.d);
        assert.equal(controllable.length, 1);
        assert.equal(controllable[0].i, 'dev1');

        // Resume on the explicitly selected device_id.
        const resumed = await new Promise(resolve => companion.command('sp', 'play', { d: 'dev1' }, resolve, { budget: 8000 }));
        assert.equal(resumed.ok, 1);
        const playFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(playFrame.op, 'play');
        assert.deepEqual(playFrame.a, { d: 'dev1' });
        assert.equal(playFrame.dl, 7000);
        assert.ok(playFrame.cid);
        assert.equal(viewLib.snapshotView(resumed.d, 1000).playLabel, 'Pause');

        // Start a playlist on the selected device_id.
        state.onSend = msg => {
            if (msg.op === 'playpl') {
                return { respondWith: { ok: 1, d: playing } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };
        const started = await new Promise(resolve => companion.command('sp', 'playpl', { u: 'spotify:playlist:pl1', off: 2, d: 'dev1' }, resolve, { budget: 8000 }));
        assert.equal(started.ok, 1);
        const playlistFrame = frameOf(state.sent, state.sent.length - 1);
        assert.deepEqual(playlistFrame.a, { u: 'spotify:playlist:pl1', off: 2, d: 'dev1' });
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
        fs.rmSync(viewDir, { recursive: true, force: true });
    }
});

test('Spotify 1.0.6 Library flow: liked songs, saved albums, album tracks and device_id playback', async () => {
    const { engine, state } = makeEngine();
    const { companion, dir } = await loadCompanion(engine);
    const { view: viewLib, dir: viewDir } = await loadSpotifyView();
    try {
        state.onSend = () => ({ respondWith: { ok: 1, d: {} } });
        await startCompanion(companion);
        companion.openSession();
        const snapshot = {
            p: 1, ti: 'Track', ar: 'Artist', du: 180_000, po: 0, vo: 50,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 1, x: 0, st: 0, nx: 10_000
        };
        state.onSend = msg => {
            if (msg.op === 'liked') {
                return { respondWith: { ok: 1, d: {
                    it: [
                        { i: 't1', n: 'Liked One', a: 'Artist A' },
                        { i: 't2', n: 'Liked Two', a: 'Artist B' }
                    ],
                    mr: 1, off: msg.a.off || 0
                } } };
            }
            if (msg.op === 'albs') {
                return { respondWith: { ok: 1, d: {
                    it: [{ i: 'alb1', n: 'Saved Album', a: 'Album Artist' }],
                    mr: 0, off: msg.a.off || 0
                } } };
            }
            if (msg.op === 'albi') {
                return { respondWith: { ok: 1, d: {
                    it: [
                        { i: 'track1', n: 'Track One', a: 'Album Artist' },
                        { i: 'track2', n: 'Track Two', a: 'Album Artist' }
                    ],
                    mr: 1, off: msg.a.off || 0
                } } };
            }
            if (msg.op === 'play') {
                return { respondWith: { ok: 1, d: snapshot } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };

        const liked = await new Promise(resolve => companion.request('sp', 'liked', { off: 0 }, resolve, { budget: 6000 }));
        assert.equal(liked.ok, 1);
        const likedFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(likedFrame.op, 'liked');
        assert.equal(likedFrame.dl, 5000);
        assert.deepEqual(likedFrame.a, { off: 0 });
        assert.equal(viewLib.pageItems(liked.d).length, 2);
        assert.equal(viewLib.pageHasMore(liked.d), true);
        assert.equal(viewLib.trackLabel(viewLib.pageItems(liked.d)[0].n, viewLib.pageItems(liked.d)[0].a), 'Liked One - Artist A');

        // Tap a liked song: play with track URI + selected device_id.
        const playedLiked = await new Promise(resolve => companion.command('sp', 'play', { u: 'spotify:track:t1', d: 'dev1' }, resolve, { budget: 8000 }));
        assert.equal(playedLiked.ok, 1);
        const likedPlayFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(likedPlayFrame.op, 'play');
        assert.equal(likedPlayFrame.dl, 7000);
        assert.ok(likedPlayFrame.cid);
        assert.deepEqual(likedPlayFrame.a, { u: 'spotify:track:t1', d: 'dev1' });

        const albums = await new Promise(resolve => companion.request('sp', 'albs', { off: 0 }, resolve, { budget: 6000 }));
        assert.equal(albums.ok, 1);
        const albumRows = viewLib.pageItems(albums.d);
        assert.equal(albumRows.length, 1);
        assert.equal(albumRows[0].i, 'alb1');
        assert.equal(viewLib.pageHasMore(albums.d), false);

        const albumTracks = await new Promise(resolve => companion.request('sp', 'albi', { id: 'alb1', off: 0 }, resolve, { budget: 6000 }));
        assert.equal(albumTracks.ok, 1);
        const trackFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(trackFrame.op, 'albi');
        assert.deepEqual(trackFrame.a, { id: 'alb1', off: 0 });
        assert.equal(viewLib.pageItems(albumTracks.d).length, 2);

        // Start an album from the beginning or a selected track (context_uri + offset + device_id).
        const playedAlbum = await new Promise(resolve => companion.command('sp', 'play', { c: 'spotify:album:alb1', off: 2, d: 'dev1' }, resolve, { budget: 8000 }));
        assert.equal(playedAlbum.ok, 1);
        const albumPlayFrame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(albumPlayFrame.op, 'play');
        assert.equal(albumPlayFrame.dl, 7000);
        assert.ok(albumPlayFrame.cid);
        assert.deepEqual(albumPlayFrame.a, { c: 'spotify:album:alb1', off: 2, d: 'dev1' });
    } finally {
        companion.end();
        fs.rmSync(dir, { recursive: true, force: true });
        fs.rmSync(viewDir, { recursive: true, force: true });
    }
});

test('Selection persists across page modules; picker pending play carries target and device_id', async () => {
    const store = {};
    let failWrite = false;
    const fakeFile = {
        readText(opts) {
            setTimeout(() => {
                if (Object.prototype.hasOwnProperty.call(store, opts.uri)) {
                    opts.success({ text: store[opts.uri] });
                } else {
                    opts.fail();
                }
            }, 10);
        },
        writeText(opts) {
            setTimeout(() => {
                if (failWrite) {
                    opts.fail();
                } else {
                    store[opts.uri] = opts.text;
                    opts.success();
                }
            }, 25);
        }
    };
    const originalRequire = globalThis.requireModule;
    globalThis.requireModule = function (name) {
        if (name === '@system.file') {
            return fakeFile;
        }
        return currentEngine;
    };
    const dir1 = copyWatchSources(['selection.js']);
    const dir2 = copyWatchSources(['selection.js']);
    const { engine, state } = makeEngine();
    const { companion, dir: compDir } = await loadCompanion(engine);
    const { view: viewLib, dir: viewDir } = await loadSpotifyView();
    globalThis.requireModule = function (name) {
        if (name === '@system.file') {
            return fakeFile;
        }
        return currentEngine;
    };
    try {
        const selA = (await import(pathToFileURL(path.join(dir1, 'selection.js')).href)).default;
        const selB = (await import(pathToFileURL(path.join(dir2, 'selection.js')).href)).default;
        await new Promise(resolve => selA.load(resolve));
        assert.equal(selA.deviceId, '');
        let navigated = false;
        const navigation = new Promise((resolve, reject) => {
            selA.navigate({ replace({ uri }) {
                assert.equal(uri, 'pages/devices/devices');
                navigated = true;
                selB.load(resolve);
            } }, 'pages/devices/devices', {
                deviceId: 'dev-iphone', deviceName: 'iPhone', returnUri: 'pages/liked/liked',
                pendingOp: 'play', pendingArgs: { u: 'spotify:track:t1' }
            }, reject);
        });
        assert.equal(navigated, false);
        await navigation;
        assert.ok(Buffer.byteLength(store['internal://app/watchplayer-selection.json']) > 127);
        assert.equal(selB.deviceId, 'dev-iphone');
        assert.equal(selB.deviceName, 'iPhone');
        assert.equal(selB.pendingOp, 'play');
        assert.deepEqual(selB.pendingArgs, { u: 'spotify:track:t1' });
        assert.equal(selB.returnUri, 'pages/liked/liked');

        // Distinct idle/empty/rejection/timeout wording.
        assert.equal(viewLib.idleDeviceState(false, false).title, 'Open Spotify on a device');
        assert.equal(viewLib.idleDeviceState(true, true).hint, 'Next: tap Resume');
        assert.equal(viewLib.commandRejection('nodevice').title, 'Playback rejected');
        assert.equal(viewLib.commandRejection('nodevice').kind, 'spotify');
        assert.equal(viewLib.commandRejection('timeout').title, 'Disconnected');
        assert.equal(viewLib.commandRejection('timeout').kind, 'timeout');
        assert.equal(viewLib.idleDeviceState(false, false).title !== viewLib.errorView('timeout').stateTitle, true);

        // Picker confirms the chosen device and sends the pending intent with device_id.
        await startCompanion(companion);
        companion.openSession();
        const snapshot = {
            p: 1, ti: 'Liked One', ar: 'Artist A', du: 180_000, po: 0, vo: 50,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 1, x: 0, st: 0, nx: 10_000
        };
        state.onSend = msg => {
            if (msg.op === 'play') {
                return { respondWith: { ok: 1, d: snapshot } };
            }
            return { respondWith: { ok: 1, d: {} } };
        };
        const args = Object.assign({}, selB.pendingArgs, { d: selB.deviceId });
        const played = await new Promise(resolve => companion.command('sp', selB.pendingOp, args, resolve, { budget: 8000 }));
        assert.equal(played.ok, 1);
        const frame = frameOf(state.sent, state.sent.length - 1);
        assert.equal(frame.op, 'play');
        assert.equal(frame.dl, 7000);
        assert.ok(frame.cid);
        assert.deepEqual(frame.a, { u: 'spotify:track:t1', d: 'dev-iphone' });
        const ready = viewLib.snapshotView(played.d, 1000);
        assert.equal(ready.mode, 'ready');
        assert.equal(ready.playLabel, 'Pause');

        // Standalone selection persists with no pending intent; player shows Selected + Resume hint.
        assert.equal(await new Promise(resolve => {
            selB.save({ pendingOp: '', pendingArgs: null, returnUri: '' }, resolve);
        }), true);
        await new Promise(resolve => selA.load(resolve));
        assert.equal(selA.deviceId, 'dev-iphone');
        assert.equal(selA.pendingOp, '');
        assert.equal(viewLib.idleDeviceState(true, true).hint, 'Next: tap Resume');
        selA.setPosition('liked', 8);
        selA.setPosition('devices', 4);
        assert.equal(await new Promise(resolve => selA.save({}, resolve)), true);
        await new Promise(resolve => selB.load(resolve));
        assert.equal(selB.getPosition('liked', 0), 8);
        assert.equal(selB.getPosition('devices', 0), 4);
        const selectionSrc = fs.readFileSync(path.join(commonDir, 'selection.js'), 'utf8');
        assert.ok(!selectionSrc.includes('noVol'), 'no persistent watch-side volume short circuit');
        failWrite = true;
        await new Promise((resolve, reject) => {
            selA.navigate({ replace() {
                reject(new Error('Navigation occurred after a failed save'));
            } }, 'pages/player/player', { deviceId: '' }, function (error) {
                assert.equal(error, 'Could not save selection');
                resolve();
            });
        });
        assert.equal(selA.deviceId, 'dev-iphone');
    } finally {
        globalThis.requireModule = originalRequire;
        companion.end();
        fs.rmSync(dir1, { recursive: true, force: true });
        fs.rmSync(dir2, { recursive: true, force: true });
        fs.rmSync(compDir, { recursive: true, force: true });
        fs.rmSync(viewDir, { recursive: true, force: true });
    }
});

test('Volume page keeps write targets stable and Refresh resolves the current device', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'watch-volume-test-'));
    try {
        fs.writeFileSync(path.join(dir, 'package.json'), '{"type":"module"}');
        fs.mkdirSync(path.join(dir, 'pages/volume'), { recursive: true });
        const srcPath = path.join(root, 'entry/src/main/js/default/pages/volume/volume.js');
        let src = fs.readFileSync(srcPath, 'utf8');
        src = src.replace("import router from '@system.router';", "import router from './stub-router.js';");
        src = src.replace("import companion from '../../common/companion.js';", "import companion from './stub-companion.js';");
        src = src.replace("import viewLib from '../../common/spotifyView.js';", "import viewLib from './stub-view.js';");
        src = src.replace("import selection from '../../common/selection.js';", "import selection from './stub-selection.js';");
        fs.writeFileSync(path.join(dir, 'pages/volume/volume.js'), src);
        fs.writeFileSync(path.join(dir, 'pages/volume/stub-router.js'), "export default { replace() {} };");
        fs.writeFileSync(path.join(dir, 'pages/volume/stub-view.js'),
            "export default { truncateText(t) { return String(t || ''); }, shortError(c) { return String(c || 'Error'); }, errorView(c) { return { stateTitle: String(c || 'Error'), stateHint: '' }; } };");
        fs.writeFileSync(path.join(dir, 'pages/volume/stub-selection.js'),
            "const sel = { deviceId: 'devB', deviceName: 'Speaker B', load(cb) { cb(sel); } }; export default sel;");
        fs.writeFileSync(path.join(dir, 'pages/volume/stub-companion.js'),
            "export default { openSession() {}, start() {}, onShow() {}, onHide() {}, end() {}, " +
            "request(svc, op, args, cb) { globalThis.__volumeHarness.request(svc, op, args, cb); }, " +
            "command(svc, op, args, cb) { globalThis.__volumeHarness.command(svc, op, args, cb); } };");

        const calls = [];
        const harness = {
            volstate: { di: 'devB', dn: 'Speaker B', vo: 20, xp: 1, la: 0 },
            commandResponse: { ok: 1, d: { di: 'devB', dn: 'Speaker B', vo: 60, xp: 1, la: 0 } },
            commandDelay: 5,
            volstateDelay: 5,
            volstateError: '',
            localAvailable: false,
            localStepResponse: { ok: 0, e: 'disabled' },
            request(svc, op, args, cb) {
                calls.push({ kind: 'req', svc, op, args });
                if (op === 'volstate') {
                    setTimeout(() => cb(harness.volstateError
                        ? { ok: 0, e: harness.volstateError }
                        : { ok: 1, d: Object.assign({}, harness.volstate) }), harness.volstateDelay);
                } else {
                    setTimeout(() => cb(harness.localAvailable
                        ? { ok: 1, d: { xp: 1, vo: 45 } }
                        : { ok: 0, e: 'disabled' }), 5);
                }
            },
            command(svc, op, args, cb) {
                calls.push({ kind: 'cmd', svc, op, args });
                if (op === 'vol') {
                    setTimeout(() => cb(harness.commandResponse), harness.commandDelay);
                } else {
                    setTimeout(() => cb(harness.localStepResponse), 5);
                }
            }
        };
        globalThis.__volumeHarness = harness;
        const mod = await import(pathToFileURL(path.join(dir, 'pages/volume/volume.js')).href + '?v=' + Date.now());
        const { default: selection } = await import(pathToFileURL(path.join(dir, 'pages/volume/stub-selection.js')).href);
        const vm = Object.assign({}, mod.default, mod.default.data);
        vm.$refs = { volumeSlider: { rotation() {} } };
        try {
            vm.onInit();
            vm.onShow();
            await waitFor(() => vm.showControls === true, 500, 'initial volstate');
            assert.equal(vm.spotifyDeviceId, 'devB');
            assert.equal(vm.volumeText, '20%');
            const first = calls.filter(c => c.op === 'volstate')[0];
            assert.deepEqual(first.args, { d: 'devB' }, 'volstate must resolve the selected device B');

            // Refresh during the 320ms debounce cancels the queued write.
            vm.onVolumeChange({ value: 70 });
            vm.doRefresh();
            await wait(400);
            assert.equal(calls.filter(c => c.kind === 'cmd' && c.op === 'vol').length, 0,
                'Refresh must cancel pending debounced volume input');
            assert.ok(calls.filter(c => c.op === 'volstate').length >= 2, 'Refresh must re-read the device state');

            // A change after Refresh writes to resolved B and reads back B's value.
            vm.onVolumeChange({ value: 60 });
            await wait(380);
            const volCalls = calls.filter(c => c.kind === 'cmd' && c.op === 'vol');
            assert.equal(volCalls.length, 1);
            assert.deepEqual(volCalls[0].args, { v: 60, d: 'devB' });
            assert.equal(vm.volumeText, '60%');

            // A readback naming another device (active A) must not replace B's value.
            harness.commandResponse = { ok: 1, d: { di: 'devA', dn: 'Speaker A', vo: 5, xp: 1, la: 0 } };
            vm.onVolumeChange({ value: 50 });
            await wait(380);
            assert.equal(vm.volumeText, '60%', 'active device A must not substitute for selected B');
            assert.equal(vm.err, 'Volume device changed');

            // Accepted PUT with unavailable readback (vo=-1, uv=1): show unverified and
            // refresh the same device without a second PUT.
            const putsBefore = calls.filter(c => c.kind === 'cmd' && c.op === 'vol').length;
            const volstatesBefore = calls.filter(c => c.op === 'volstate').length;
            harness.commandResponse = { ok: 1, d: { di: 'devB', dn: 'Speaker B', vo: -1, xp: 1, la: 0, uv: 1, rq: 45 } };
            harness.volstate = { di: 'devB', dn: 'Speaker B', vo: 45, xp: 1, la: 0 };
            harness.volstateDelay = 120;
            vm.onVolumeChange({ value: 45 });
            await wait(350);
            assert.equal(vm.volumeText, '--', 'unverified level must not show a substituted value');
            assert.equal(vm.stateTitle, 'Level unverified');
            assert.equal(vm.showState, true, 'the state panel exposes Refresh');
            assert.equal(vm.showControls, false);
            assert.equal(vm.sliderDisabled, true);
            assert.equal(calls.filter(c => c.kind === 'cmd' && c.op === 'vol').length, putsBefore + 1,
                'exactly one PUT for the accepted write');
            await wait(160);
            assert.ok(calls.filter(c => c.op === 'volstate').length > volstatesBefore,
                'unverified readback must refresh the same device with volstate');
            assert.equal(calls.filter(c => c.kind === 'cmd' && c.op === 'vol').length, putsBefore + 1,
                'unverified readback must not repeat the PUT');
            const refreshState = calls.filter(c => c.op === 'volstate').slice(-1)[0];
            assert.deepEqual(refreshState.args, { d: 'devB' }, 'refresh must target the same resolved device');
            assert.equal(vm.volumeText, '45%', 'refresh readback should replace unverified level');

            selection.deviceId = '';
            selection.deviceName = '';
            harness.volstateDelay = 5;
            harness.volstate = { di: 'devA', dn: 'Speaker A', vo: 32, xp: 1 };
            vm.onShow();
            await waitFor(() => vm.spotifyDeviceId === 'devA', 500, 'Auto resolves active A on entry');
            assert.deepEqual(calls.filter(c => c.op === 'volstate').at(-1).args, {});

            harness.commandResponse = { ok: 1, d: { di: 'devA', uv: 1, vo: -1 } };
            harness.volstateError = 'nodevice';
            vm.onVolumeChange({ value: 38 });
            await waitFor(() => vm.stateTitle === 'Level unverified' && vm.stateHint === 'Tap Refresh',
                800, 'failed readback leaves the Refresh panel visible');
            assert.deepEqual(calls.filter(c => c.op === 'volstate').at(-1).args, { d: 'devA' });
            assert.equal(vm.showState, true);
            assert.equal(vm.showControls, false);
            vm.onVolumeChange({ value: 42 });
            assert.equal(vm.volumeTimer, null, 'unverified input cannot schedule another write');

            harness.volstateError = '';
            harness.volstate = { di: 'devB', dn: 'Speaker B', vo: 54, xp: 1 };
            vm.doRefresh();
            await waitFor(() => vm.spotifyDeviceId === 'devB', 500, 'manual Refresh resolves newly active B');
            assert.deepEqual(calls.filter(c => c.op === 'volstate').at(-1).args, {});
            assert.equal(vm.volumeText, '54%');
            assert.equal(vm.sliderDisabled, false);

            harness.localAvailable = true;
            const requestsBeforeRefresh = calls.length;
            vm.doRefresh();
            assert.deepEqual(calls.slice(requestsBeforeRefresh, requestsBeforeRefresh + 2)
                .map(c => [c.svc, c.op]), [['mv', 'state'], ['sp', 'volstate']]);
            await waitFor(() => vm.localShown, 500, 'local volume is available');
            harness.localStepResponse = { ok: 1, d: { ap: 1, bf: 30, rq: 24, af: 25 } };
            vm.localDown();
            vm.localDown();
            assert.equal(vm.localText, 'Lowering...');
            await waitFor(() => !vm.localBusy, 500, 'down response returns');
            assert.equal(vm.localText, 'iPhone 30% -> 25%');
            vm.localUp();
            await waitFor(() => !vm.localBusy, 500, 'up response returns');
            assert.deepEqual(calls.filter(c => c.svc === 'mv' && c.op === 'step').map(c => c.args),
                             [{ d: -1 }, { d: 1 }]);
        } finally {
            vm.onDestroy();
            delete globalThis.__volumeHarness;
        }
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test('Big targets: 72px full-width rows, four rows max, visible Back and inset Now Playing', async () => {
    const listPages = ['library', 'liked', 'albums', 'album', 'playlists', 'playlist', 'devices'];
    for (const name of listPages) {
        const hml = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages', name, name + '.hml'), 'utf8');
        const css = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages', name, name + '.css'), 'utf8');
        const rows = (hml.match(/<div class="row"/g) || []).length;
        assert.ok(rows > 0 && rows <= 4, name + ' must show at most four rows');
        assert.ok(!hml.includes('{{n4}}') && !hml.includes('{{show4}}'), name + ' must not render a fifth row');
        assert.ok(/<div class="backbtn"[^>]*onclick=/.test(hml), name + ' must have a Back button');
        assert.ok(hml.includes('<text class="smallbtn">Back</text>'), name + ' Back button must be visible');
        assert.ok(/\.row\s*\{[^}]*width:\s*376px/s.test(css), name + ' rows must span the safe width');
        assert.ok(/\.row\s*\{[^}]*height:\s*(7[2-9]|[89][0-9])px/s.test(css), name + ' rows must be at least 72px high');
        assert.ok(/\.backbtn\s*\{[^}]*height:\s*(4[4-9]|[5-9][0-9])px/s.test(css), name + ' Back hit area must be large');
    }
    for (const name of ['liked', 'album', 'playlist']) {
        const hml = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages', name, name + '.hml'), 'utf8');
        const js = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages', name, name + '.js'), 'utf8');
        assert.ok(hml.includes('rowtitle') && hml.includes('rowartist'), name + ' must render title/artist lines');
        assert.ok(hml.includes('{{n0}}') && hml.includes('{{a0}}'), name + ' must render track rows');
        assert.ok(js.includes('var PAGE = 4;') && js.includes('this.off - PAGE') && js.includes('this.off + PAGE'),
            name + ' must page by 4');
    }
    const devicesJs = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/devices/devices.js'), 'utf8');
    assert.ok(devicesJs.includes('Auto (active device)') && devicesJs.includes('pageSize = 4'),
        'Devices must give Auto its own row and page at most four rows');
    const playerCss = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/player/player.css'), 'utf8');
    assert.ok(/\.topbar\s*\{[^}]*width:\s*360px[^}]*margin-top:\s*14px/s.test(playerCss),
        'Now Playing header must be inset from top corners');
    assert.ok(/\.bottomrow\s*\{[^}]*width:\s*360px/s.test(playerCss) &&
              /\.hintline\s*\{[^}]*width:\s*360px/s.test(playerCss),
        'Now Playing footer must be inset from corners');
    const playerHml = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/player/player.hml'), 'utf8');
    assert.ok(playerHml.includes('stateselected') && playerHml.includes('{{stateSelected}}'),
        'Now Playing idle panel must show Selected device');
});

test('Seek slider is wide and debounced; volume view owns crown focus', async () => {
    const playerHml = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/player/player.hml'), 'utf8');
    const playerJs = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/player/player.js'), 'utf8');
    const playerCss = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/player/player.css'), 'utf8');
    assert.ok(playerHml.includes('<slider') && playerHml.includes('onSeekChange') &&
              playerHml.includes('max="100"'), 'Now Playing must use a duration slider');
    assert.ok(!playerHml.includes('class="bar"'), 'the thin progress bar must be gone');
    assert.ok(/\.seek\s*\{[^}]*width:\s*35[0-9]px[^}]*height:\s*(4[0-9]|[5-9][0-9])px/s.test(playerCss),
        'seek slider must be wide with a large touch area');
    assert.ok(playerJs.includes('setTimeout(function ()') && playerJs.includes('commitSeek') &&
              playerJs.includes('onSeekResult') && playerJs.includes('restoreSeekPosition'),
        'seek must debounce one command and restore position on rejection');
    assert.ok(playerJs.includes('if (that.draggingSeek)') && playerJs.includes('seekDisabled'),
        'polling/interpolation must not move the thumb while dragging');

    const volumeHml = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/volume/volume.hml'), 'utf8');
    const volumeJs = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/volume/volume.js'), 'utf8');
    const config = JSON.parse(fs.readFileSync(path.join(root, 'entry/src/main/config.json'), 'utf8'));
    assert.ok(config.module.js[0].pages.includes('pages/volume/volume'), 'volume page must be registered');
    assert.ok(volumeHml.includes('<slider') && volumeHml.includes('onVolumeChange'), 'volume view must use a slider');
    assert.ok(volumeJs.includes("rotation({ focus: true })") && volumeJs.includes("rotation({ focus: false })"),
        'volume view must request and release crown focus');
    assert.ok(volumeJs.includes("companion.command('sp', 'vol'"), 'volume view must use the existing vol command');
    assert.match(volumeHml, /show="{{showState}}"[\s\S]*onclick="doRefresh"/,
        'volume recovery state panel must contain Refresh');
    assert.ok(volumeJs.includes('latchRejectedDevice') && !volumeJs.includes('setNoVol') && !volumeJs.includes('noVol'),
        'watch must not keep a persistent volume short circuit; phone owns the latch');
    assert.ok(volumeJs.includes('var targetId = this.spotifyDeviceId;') && volumeJs.includes('args = { v: next, d: targetId }'),
        'volume writes must use the resolved Connect device id');
    assert.ok(volumeJs.includes('result.d.di') && volumeJs.includes('Volume device changed'),
        'volume readback must reject another device id');
    assert.ok(volumeJs.includes("companion.command('mv', 'step'"), 'local action must use the separate mv service');
    assert.ok(volumeJs.includes('this.epoch += 1') && volumeJs.includes('that.epoch !== token'),
        'stale volume replies after exit must be ignored');
    assert.ok(volumeJs.includes('clearTimers') && volumeJs.includes('releaseCrown'),
        'a latched rejection must stop queued writes and release crown focus');
    const volumeCss = fs.readFileSync(path.join(root, 'entry/src/main/js/default/pages/volume/volume.css'), 'utf8');
    assert.match(volumeHml, /onclick="localDown"/);
    assert.match(volumeHml, /onclick="localUp"/);
    assert.match(volumeHml, /onclick="localDown"[\s\S]*onclick="localUp"/);
    assert.match(volumeCss, /\.localbtn\s*\{[^}]*width: 172px;[^}]*height: 76px;/);
    assert.ok(volumeJs.includes('setTimeout(function ()') && volumeJs.includes('320'),
        'rapid crown changes must be coalesced');
});

test('Player local volume, crown focus and swipe navigation', async () => {
    const base = path.join(root, 'entry/src/main/js/default/pages');
    const playerHml = fs.readFileSync(path.join(base, 'player/player.hml'), 'utf8');
    const playerJs = fs.readFileSync(path.join(base, 'player/player.js'), 'utf8');
    assert.match(playerHml, /onswipe="onSwipe"/);
    assert.match(playerHml, /ref="localVolumeSlider"/);
    assert.match(playerHml, /onLocalVolumeChange/);
    assert.match(playerHml, /onclick="focusLocalVolume"/);
    assert.match(playerHml, /onclick="focusSeek"/);
    assert.ok(playerJs.includes("companion.request('mv', 'state'"));
    assert.ok(playerJs.includes("companion.command('mv', 'set'"));
    assert.ok(playerJs.includes('slider.rotation({ focus: true })'));
    assert.ok(playerJs.includes("event.direction === 'right'") && playerJs.includes('app.terminate()'));
    assert.ok(playerJs.includes('focusSeek'));

    const pages = {
        player: 'app.terminate()',
        volume: 'goBack()',
        library: 'goBack()',
        liked: 'goBack()',
        albums: 'goBack()',
        album: 'goAlbums()',
        playlists: 'goBack()',
        playlist: 'goLists()',
        devices: 'goBack()'
    };
    for (const [page, action] of Object.entries(pages)) {
        const hml = fs.readFileSync(path.join(base, page, page + '.hml'), 'utf8');
        const js = fs.readFileSync(path.join(base, page, page + '.js'), 'utf8');
        assert.match(hml, /onswipe="onSwipe"/, page + ' must bind swipe');
        assert.ok(js.includes("event.direction === 'right'"), page + ' must check swipe direction');
        assert.ok(js.includes(action), page + ' must perform ' + action + ' on right swipe');
    }
    const volumeCss = fs.readFileSync(path.join(base, 'volume/volume.css'), 'utf8');
    assert.match(volumeCss, /\.backbtn\s*\{[^}]*width:\s*124px;[^}]*height:\s*56px;/);
});

test('Snapshot exposes volume and seek restrictions; seek preview clamps to duration', async () => {
    const { view: viewLib, dir } = await loadSpotifyView();
    try {
        const base = {
            p: 1, ti: 'Track', ar: 'Artist', du: 180_000, po: 30_000, vo: 37,
            dv: 'iPhone', xp: 1, av: 1, no: 0, ad: 0, lk: 0, x: 0, st: 0, nx: 10_000
        };
        const ready = viewLib.snapshotView(base, 1000);
        assert.equal(ready.volume, 37);
        assert.equal(ready.supportsVolume, true);
        assert.equal(ready.seekDisabled, false);
        const preview = viewLib.seekPreview(ready, 90_000);
        assert.equal(preview.elapsedText, '1:30');
        assert.equal(preview.durationText, '3:00');
        assert.ok(preview.progressWidth > 0);
        assert.equal(viewLib.seekPreview(ready, 900_000).elapsedText, '3:00');
        assert.equal(viewLib.progressPercent(ready, 90_000), 50);
        assert.equal(viewLib.seekTargetMs(ready, 50), 90_000);
        const restricted = viewLib.snapshotView(Object.assign({}, base, { x: 16 }), 1000);
        assert.equal(restricted.seekDisabled, true);
        const volumeOnly = viewLib.snapshotView(Object.assign({}, base, { xp: 0, vo: 37 }), 1000);
        assert.equal(volumeOnly.supportsVolume, true, 'a known volume_percent allows trying vol');
        const noVolume = viewLib.snapshotView(Object.assign({}, base, { xp: 0, vo: -1 }), 1000);
        assert.equal(noVolume.supportsVolume, false);
        assert.equal(noVolume.volume, -1);
        assert.equal(viewLib.shortError('novol'), 'Volume not supported');
        assert.equal(viewLib.shortError('volfail'), 'No volume change');
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

function assertEqualsNumber(actual, expected) {
    assert.ok(Math.abs(actual - expected) < 0.001, actual + ' !== ' + expected);
}

// ---------------------------------------------------------------------------

let failed = 0;
let passed = 0;
for (const item of tests) {
    const started = Date.now();
    try {
        await item.fn();
        passed += 1;
        console.log('PASS ' + item.name + ' (' + (Date.now() - started) + ' ms)');
    } catch (error) {
        failed += 1;
        console.error('FAIL ' + item.name);
        console.error(error && error.stack ? error.stack : error);
    }
}
console.log('\nWatch SDK tests: ' + passed + ' passed, ' + failed + ' failed');
if (failed > 0) {
    process.exitCode = 1;
}
