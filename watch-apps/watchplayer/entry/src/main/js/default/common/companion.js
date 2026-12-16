// companion.js — the small watch-side request/response SDK from the approved plan.
// It sits on top of the verified bridge.js and adds:
//  - a page session id (sid) and request ids
//  - one coordinated deadline per request (total budget, phone gets dl = budget - 1000)
//  - one in-flight transport request with a bounded, prioritized queue (commands first)
//  - cancellation of queued/in-flight requests; safe lifecycle cleanup on hide/destroy
//  - bounded transport retry with backoff for failed sends (idempotent; same cid for commands)
//  - exact UTF-8 byte size enforcement at the 1000-byte transport limit
//  - adaptive poll scheduling from the phone's next-poll hint (nx)
//  - link status events and bounded bridge-start retries
// ES5-style: no Promises, no async/await, no optional chaining.
import bridge from './bridge.js';

var MAX_BYTES = 1000;
var MIN_BUDGET = 2000;
var MIN_POLL_MS = 1000;
var MAX_POLL_MS = 120000;
var MAX_ACTIVE = 4;              // 1 in flight + up to 3 queued
var MAX_SEND_RETRIES = 1;        // retry a failed send once, with backoff
var SEND_RETRY_DELAY_MS = 250;
var START_RETRY_MAX = 5;
var START_RETRY_BASE_MS = 500;
var START_RETRY_CAP_MS = 5000;

var session = null;
var lastLinked = false;
var lastError = '';
var statusListeners = [];
var startRetryTimer = null;
var startRetryAttempt = 0;
var pageActive = false;
var lastStartReport = null;

function noop() {}

function nowMs() {
    return Date.now();
}

function clamp(value, min, max) {
    if (value < min) {
        return min;
    }
    if (value > max) {
        return max;
    }
    return value;
}

function safeCall(fn, arg) {
    if (!fn) {
        return;
    }
    try {
        fn(arg);
    } catch (e) {
        // A page callback must never break the request scheduler.
    }
}

function randomText(length) {
    var alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    var text = '';
    for (var i = 0; i < length; i++) {
        text += alphabet.charAt(Math.floor(Math.random() * alphabet.length));
    }
    return text;
}

// Returns the exact UTF-8 byte count, or -1 for a string with a lone surrogate.
function utf8Length(text) {
    var bytes = 0;
    for (var i = 0; i < text.length; i++) {
        var code = text.charCodeAt(i);
        if (code < 0x80) {
            bytes += 1;
        } else if (code < 0x800) {
            bytes += 2;
        } else if (code >= 0xD800 && code <= 0xDBFF) {
            var low = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
            if (low >= 0xDC00 && low <= 0xDFFF) {
                bytes += 4;
                i += 1;
            } else {
                return -1;
            }
        } else if (code >= 0xDC00 && code <= 0xDFFF) {
            return -1;
        } else {
            bytes += 3;
        }
    }
    return bytes;
}

function makeFrame(object) {
    var text;
    try {
        text = JSON.stringify(object);
    } catch (e) {
        return { error: 'bad' };
    }
    var bytes = utf8Length(text);
    if (bytes < 0) {
        return { error: 'bad' };
    }
    if (bytes > MAX_BYTES) {
        return { error: 'too_big' };
    }
    return { text: text, bytes: bytes };
}

function notifyStatus(linked) {
    var listeners = statusListeners.slice();
    for (var i = 0; i < listeners.length; i++) {
        safeCall(listeners[i], linked);
    }
}

function setLinked(value) {
    var linked = !!value;
    if (session) {
        session.linked = linked;
    }
    if (lastLinked !== linked) {
        lastLinked = linked;
        notifyStatus(linked);
    }
}

function clearPoll() {
    if (session && session.pollTimer) {
        clearTimeout(session.pollTimer);
        session.pollTimer = null;
    }
}

function clearStartRetry() {
    if (startRetryTimer) {
        clearTimeout(startRetryTimer);
        startRetryTimer = null;
    }
}

function idInUse(id) {
    if (!session) {
        return false;
    }
    if (session.active && (session.active.id === id || session.active.wireId === id)) {
        return true;
    }
    for (var i = 0; i < session.queue.length; i++) {
        if (session.queue[i].id === id) {
            return true;
        }
    }
    return false;
}

function nextId() {
    if (!session) {
        return 0;
    }
    var tries = 0;
    do {
        session.seq += 1;
        if (session.seq > 32767) {
            session.seq = 1;
        }
        tries += 1;
    } while (idInUse(session.seq) && tries < 32767);
    return session.seq;
}

function clearEntryTimers(entry) {
    if (entry.timer) {
        clearTimeout(entry.timer);
        entry.timer = null;
    }
    if (entry.retryTimer) {
        clearTimeout(entry.retryTimer);
        entry.retryTimer = null;
    }
}

function removeFromQueue(entry) {
    if (!session) {
        return;
    }
    for (var i = 0; i < session.queue.length; i++) {
        if (session.queue[i] === entry) {
            session.queue.splice(i, 1);
            return;
        }
    }
}

function finishEntry(entry, errorCode, response, skipPump) {
    if (!entry || entry.done) {
        return;
    }
    entry.done = true;
    clearEntryTimers(entry);
    if (session) {
        removeFromQueue(entry);
        if (session.active === entry) {
            session.active = null;
        }
        if (errorCode) {
            session.lastError = errorCode;
            lastError = errorCode;
        }
    }
    if (errorCode) {
        lastError = errorCode;
    }
    var result;
    if (response) {
        result = response;
    } else {
        result = {
            ok: 0,
            e: errorCode || 'timeout',
            id: entry.wireId || entry.id,
            svc: entry.svc,
            rtt: nowMs() - entry.startedAt
        };
    }
    var callback = entry.callback;
    entry.callback = null;
    safeCall(callback, result);
    if (!skipPump && session && !session.closing && !session.active && session.queue.length > 0) {
        pump();
    }
}

function cancelAll(reason) {
    if (!session) {
        return;
    }
    session.closing = true;
    var active = session.active;
    var queued = session.queue.slice();
    session.queue = [];
    if (active) {
        finishEntry(active, reason || 'canceled');
    }
    for (var i = 0; i < queued.length; i++) {
        finishEntry(queued[i], reason || 'canceled');
    }
    session.closing = false;
}

function armDeadline(entry) {
    var remaining = entry.deadlineAt - nowMs();
    if (remaining < 0) {
        remaining = 0;
    }
    entry.timer = setTimeout(function () {
        if (!session || entry.done) {
            return;
        }
        var wasQueued = entry.state === 'queued';
        var wasSent = entry.attempts > 0;
        if (wasQueued) {
            removeFromQueue(entry);
        }
        if (session.active === entry) {
            session.active = null;
        }
        if (wasSent && !wasQueued) {
            setLinked(false);
        }
        finishEntry(entry, 'timeout');
    }, remaining);
}

function insertQueue(entry) {
    var index = session.queue.length;
    for (var i = 0; i < session.queue.length; i++) {
        if (session.queue[i].priority < entry.priority) {
            index = i;
            break;
        }
    }
    session.queue.splice(index, 0, entry);
}

function buildWireFrame(entry, wireId) {
    var frame = {
        v: 1,
        svc: entry.svc,
        t: 'req',
        sid: session.sid,
        id: wireId,
        dl: entry.budget - 1000,
        op: entry.op,
        a: entry.args
    };
    if (entry.mutating) {
        frame.cid = entry.cid;
    }
    return frame;
}

function scheduleSendRetry(entry) {
    var delay = SEND_RETRY_DELAY_MS * entry.attempts;
    entry.state = 'backoff';
    entry.retryTimer = setTimeout(function () {
        entry.retryTimer = null;
        if (!session || entry.done || session.active !== entry) {
            return;
        }
        if (nowMs() >= entry.deadlineAt) {
            finishEntry(entry, 'timeout');
            return;
        }
        sendEntry(entry);
    }, delay);
}

function sendEntry(entry) {
    if (!session || entry.done || session.active !== entry) {
        return;
    }
    if (nowMs() >= entry.deadlineAt) {
        finishEntry(entry, 'timeout');
        return;
    }
    var wireId;
    if (!entry.wireId) {
        wireId = entry.id;
    } else {
        wireId = nextId();
    }
    var frame = buildWireFrame(entry, wireId);
    var encoded = makeFrame(frame);
    if (encoded.error) {
        finishEntry(entry, encoded.error);
        return;
    }
    entry.wireId = wireId;
    entry.state = 'inflight';
    entry.attempts += 1;
    session.bytesSent += encoded.bytes;
    bridge.send(frame, function (ok) {
        if (!session || entry.done || session.active !== entry) {
            return;
        }
        if (ok) {
            setLinked(true);
            return;
        }
        setLinked(false);
        var remaining = entry.deadlineAt - nowMs();
        if (entry.attempts <= MAX_SEND_RETRIES && remaining > (SEND_RETRY_DELAY_MS * entry.attempts) + 150) {
            scheduleSendRetry(entry);
        } else {
            finishEntry(entry, 'send');
        }
    });
}

function startEntry(entry) {
    if (!session || entry.done) {
        return;
    }
    if (nowMs() >= entry.deadlineAt) {
        finishEntry(entry, 'timeout');
        return;
    }
    if (session.active) {
        insertQueue(entry);
        return;
    }
    session.active = entry;
    entry.state = 'inflight';
    sendEntry(entry);
}

function pump() {
    if (!session || session.closing || session.active || session.queue.length === 0) {
        return;
    }
    var next = session.queue.shift();
    startEntry(next);
}

function evictLowestQueued(incomingPriority) {
    if (!session) {
        return false;
    }
    var bestIndex = -1;
    var bestPriority = incomingPriority;
    for (var i = 0; i < session.queue.length; i++) {
        var candidate = session.queue[i];
        if (candidate.priority < bestPriority) {
            bestPriority = candidate.priority;
            bestIndex = i;
        }
    }
    if (bestIndex < 0) {
        return false;
    }
    var evicted = session.queue.splice(bestIndex, 1)[0];
    finishEntry(evicted, 'canceled', null, true);
    return true;
}

function handleResponse(message) {
    if (!message || message.t !== 'res' || !session) {
        return;
    }
    if (message.sid !== session.sid) {
        return; // old page session or unknown sender
    }
    var active = session.active;
    if (!active || active.done || message.id !== active.wireId) {
        return; // late or unrelated response
    }
    var text;
    try {
        text = JSON.stringify(message);
    } catch (e) {
        finishEntry(active, 'bad');
        return;
    }
    var bytes = utf8Length(text);
    if (bytes < 0) {
        finishEntry(active, 'bad');
        return;
    }
    if (bytes > MAX_BYTES) {
        finishEntry(active, 'too_big');
        return;
    }
    session.bytesReceived += bytes;
    setLinked(true);
    session.lastError = '';
    lastError = '';
    var result = {
        ok: Number(message.ok) === 1 ? 1 : 0,
        e: message.e || '',
        d: message.d || null,
        id: message.id,
        svc: message.svc,
        rtt: nowMs() - active.startedAt
    };
    clearEntryTimers(active);
    finishEntry(active, null, result);
}

function request(svc, op, args, callback, options) {
    callback = callback || noop;
    options = options || {};
    if (!session || !session.sid) {
        safeCall(callback, { ok: 0, e: 'nosession' });
        return null;
    }
    if (session.closing) {
        safeCall(callback, { ok: 0, e: 'busy', svc: svc, rtt: 0 });
        return null;
    }
    var mutating = !!options.mutating;
    var priority = mutating ? 2 : (options.priority !== undefined ? clamp(Number(options.priority) || 0, 0, 1) : 1);
    var budget = options.budget || (mutating ? 8000 : 6000);
    if (budget < MIN_BUDGET) {
        budget = MIN_BUDGET;
    }
    var cid = null;
    if (mutating) {
        cid = options.cid || randomText(8);
    }
    var entries = (session.active ? 1 : 0) + session.queue.length;
    if (entries >= MAX_ACTIVE) {
        // A high-priority command may evict a lower-priority queued read; otherwise busy.
        if (!(mutating && evictLowestQueued(priority))) {
            safeCall(callback, { ok: 0, e: 'busy', svc: svc, rtt: 0 });
            return null;
        }
    }
    // Validate the obvious oversized payload synchronously (id=1 is the smallest frame).
    var worstCheck = makeFrame(buildWireFrame({
        svc: svc,
        op: op,
        args: args || {},
        mutating: mutating,
        cid: cid,
        budget: budget
    }, 1));
    if (worstCheck.error) {
        session.lastError = worstCheck.error;
        lastError = worstCheck.error;
        safeCall(callback, { ok: 0, e: worstCheck.error, id: 0, svc: svc, rtt: 0 });
        return null;
    }
    var started = nowMs();
    var entry = {
        id: nextId(),
        wireId: 0,
        svc: svc,
        op: op,
        args: args || {},
        mutating: mutating,
        cid: cid,
        priority: priority,
        callback: callback,
        budget: budget,
        startedAt: started,
        deadlineAt: started + budget,
        attempts: 0,
        state: 'queued',
        timer: null,
        retryTimer: null,
        done: false
    };
    armDeadline(entry);
    if (session.active && mutating && !session.active.mutating) {
        // A user command supersedes an idempotent in-flight read immediately.
        var read = session.active;
        session.active = null;
        finishEntry(read, 'canceled', null, true);
    }
    if (session.active) {
        insertQueue(entry);
    } else {
        startEntry(entry);
    }
    return entry.id;
}

function command(svc, op, args, callback, options) {
    options = options || {};
    options.mutating = true;
    return request(svc, op, args, callback, options);
}

function scheduleStartRetry(report) {
    if (startRetryTimer || startRetryAttempt >= START_RETRY_MAX) {
        return;
    }
    if (!pageActive || (session && !session.visible)) {
        return;
    }
    startRetryAttempt += 1;
    var delay = START_RETRY_BASE_MS * Math.pow(2, startRetryAttempt - 1);
    if (delay > START_RETRY_CAP_MS) {
        delay = START_RETRY_CAP_MS;
    }
    startRetryTimer = setTimeout(function () {
        startRetryTimer = null;
        if (!pageActive || (session && !session.visible)) {
            return;
        }
        bridge.start(function (problem) {
            handleBridgeStart(problem, report);
        });
    }, delay);
}

function handleBridgeStart(problem, report) {
    if (!problem) {
        startRetryAttempt = 0;
        clearStartRetry();
        setLinked(true);
        lastError = '';
        if (session) {
            session.lastError = '';
        }
        safeCall(report, '');
        return;
    }
    setLinked(false);
    lastError = problem;
    if (session) {
        session.lastError = problem;
    }
    safeCall(report, problem);
    if (pageActive) {
        scheduleStartRetry(report);
    }
}

export default {
    // ---- lifecycle --------------------------------------------------------
    start: function (report) {
        bridge.listen(handleResponse);
        clearStartRetry();
        pageActive = true;
        lastStartReport = report || noop;
        bridge.start(function (problem) {
            handleBridgeStart(problem, lastStartReport);
        });
    },

    onStatus: function (listener) {
        if (typeof listener === 'function' && statusListeners.length < 4) {
            statusListeners.push(listener);
        }
    },

    onShow: function () {
        pageActive = true;
        if (session) {
            session.visible = true;
            session.paused = false;
        }
        if (pageActive && !lastLinked && !bridge.isReady() && lastStartReport) {
            scheduleStartRetry(lastStartReport);
        }
    },

    onHide: function () {
        pageActive = false;
        if (session) {
            session.visible = false;
            session.paused = true;
            cancelAll('canceled');
            clearPoll();
            clearStartRetry();
            // Invalidate the old page session so any late response is ignored; onShow/resume
            // continues with a fresh sid and the phone retires the previous session.
            session.sid = randomText(10);
            session.seq = 0;
        }
    },

    openSession: function () {
        this.end();
        session = {
            sid: randomText(10),
            seq: 0,
            active: null,
            queue: [],
            pollTimer: null,
            visible: true,
            paused: false,
            closing: false,
            linked: lastLinked,
            lastError: lastError,
            bytesSent: 0,
            bytesReceived: 0
        };
        return session.sid;
    },

    end: function () {
        cancelAll('canceled');
        clearPoll();
        clearStartRetry();
        startRetryAttempt = 0;
        pageActive = false;
        lastStartReport = null;
        statusListeners = [];
        session = null;
    },

    // ---- requests ---------------------------------------------------------
    request: request,
    command: command,

    cancel: function (id) {
        if (!session || !id) {
            return false;
        }
        var active = session.active;
        if (active && !active.done && (active.id === id || active.wireId === id)) {
            finishEntry(active, 'canceled');
            return true;
        }
        for (var i = 0; i < session.queue.length; i++) {
            var entry = session.queue[i];
            if (entry.id === id) {
                finishEntry(entry, 'canceled');
                return true;
            }
        }
        return false;
    },

    cancelAll: function (reason) {
        cancelAll(reason || 'canceled');
    },

    // Adaptive scheduling: nx is the phone's next-poll hint in milliseconds
    // (0 = stop automatic polling while paused/idle/no active device).
    pollAfter: function (nx, callback) {
        clearPoll();
        var delay = Number(nx) || 0;
        if (delay <= 0 || !session || !session.visible || session.paused || !session.linked || session.active || session.queue.length > 0) {
            return;
        }
        delay = clamp(delay, MIN_POLL_MS, MAX_POLL_MS);
        session.pollTimer = setTimeout(function () {
            session.pollTimer = null;
            if (session && session.visible && !session.paused && session.linked && !session.active && session.queue.length === 0) {
                safeCall(callback);
            }
        }, delay);
    },

    // ---- diagnostics ------------------------------------------------------
    status: function () {
        if (!session) {
            return { linked: lastLinked, sid: '', pending: 0, queued: 0, error: lastError, sent: 0, received: 0 };
        }
        return {
            linked: session.linked,
            sid: session.sid,
            pending: session.active ? 1 : 0,
            queued: session.queue.length,
            error: session.lastError,
            sent: session.bytesSent,
            received: session.bytesReceived
        };
    },
    utf8Length: utf8Length
};
