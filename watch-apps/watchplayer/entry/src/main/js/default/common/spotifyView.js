// spotifyView.js — pure ES5 view logic for the WatchPlayer Spotify remote.
// No DOM, no bridge, no timers: unit-tested by tests/watch/run.mjs.
var PROGRESS_WIDTH = 400;

function num(value, fallback) {
    var n = Number(value);
    if (isNaN(n)) {
        return fallback;
    }
    return n;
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

function formatTime(ms) {
    var total = Math.floor(num(ms, 0) / 1000);
    if (total < 0) {
        total = 0;
    }
    var hours = Math.floor(total / 3600);
    var minutes = Math.floor((total % 3600) / 60);
    var seconds = total % 60;
    var ss = seconds < 10 ? '0' + seconds : String(seconds);
    if (hours > 0) {
        var mm = minutes < 10 ? '0' + minutes : String(minutes);
        return hours + ':' + mm + ':' + ss;
    }
    return minutes + ':' + ss;
}

// Truncate by code units without splitting a surrogate pair; adds an ellipsis.
function truncateText(text, maxChars) {
    var value = text === null || text === undefined ? '' : String(text);
    if (maxChars <= 0) {
        return '';
    }
    if (value.length <= maxChars) {
        return value;
    }
    var end = maxChars - 3;
    if (end < 1) {
        return value.substring(0, maxChars);
    }
    var code = value.charCodeAt(end - 1);
    if (code >= 0xD800 && code <= 0xDBFF) {
        end -= 1;
    }
    return value.substring(0, end) + '...';
}

function errorState(code) {
    switch (code) {
    case 'auth':
        return { mode: 'unauth', title: 'Not signed in', hint: 'Features > Spotify on iPhone' };
    case 'reauth':
        return { mode: 'unauth', title: 'Sign in again', hint: 'Features > Spotify on iPhone' };
    case 'denied':
        return { mode: 'denied', title: 'Not allowed', hint: 'Approve in HuaSideload' };
    case 'unverified':
        return { mode: 'denied', title: 'Verify app', hint: 'Check App permissions on iPhone' };
    case 'disabled':
        return { mode: 'denied', title: 'Spotify is off', hint: 'Enable in HuaSideload' };
    case 'premium':
        return { mode: 'premium', title: 'Premium needed', hint: 'Spotify Premium is required' };
    case 'nodevice':
        return { mode: 'nodevice', title: 'Open Spotify on a device', hint: 'Tap Devices or Refresh' };
    case 'novol':
        return { mode: 'error', title: 'Volume not available', hint: 'Spotify cannot control this device' };
    case 'volfail':
        return { mode: 'error', title: 'Volume unchanged', hint: 'No change was observed' };
    case 'quota':
        return { mode: 'error', title: 'Spotify limit', hint: 'Try again later' };
    case 'rate':
        return { mode: 'error', title: 'Spotify busy', hint: 'Tap Retry to try again' };
    case 'nosvc':
        return { mode: 'error', title: 'Service off', hint: 'Update HuaSideload on iPhone' };
    case 'noop':
        return { mode: 'error', title: 'Not supported', hint: 'Update HuaSideload on iPhone' };
    case 'too_big':
        return { mode: 'error', title: 'Too much data', hint: 'Update HuaSideload on iPhone' };
    case 'timeout':
    case 'send':
    case 'net':
    case 'nosession':
        return { mode: 'offline', title: 'Disconnected', hint: 'Open HuaSideload on iPhone' };
    case 'api':
        return { mode: 'error', title: 'Spotify error', hint: 'Tap Retry to try again' };
    case 'bad':
        return { mode: 'error', title: 'Error', hint: 'Tap Retry to try again' };
    default:
        return { mode: 'error', title: 'Error', hint: 'Tap Retry to try again' };
    }
}

function shortError(code) {
    switch (code) {
    case 'timeout':
    case 'send':
    case 'net':
        return 'Disconnected';
    case 'api':
        return 'Spotify error';
    case 'rate':
        return 'Spotify busy';
    case 'quota':
        return 'Spotify limit';
    case 'premium':
        return 'Premium needed';
    case 'nodevice':
        return 'Open Spotify on a device';
    case 'novol':
        return 'Volume not supported';
    case 'volfail':
        return 'No volume change';
    case 'auth':
    case 'reauth':
        return 'Sign in on phone';
    case 'denied':
        return 'Approve in HuaSideload';
    case 'unverified':
        return 'Verify app on phone';
    case 'disabled':
        return 'Spotify is off';
    case 'busy':
        return 'Busy, try again';
    case 'too_big':
        return 'Too much data';
    default:
        return code ? String(code) : 'Error';
    }
}

function readyView(data, nowMs, previous) {
    var x = num(data.x, 0);
    var playing = num(data.p, 0) === 1;
    var stale = num(data.st, 0) === 1;
    var duration = Math.max(0, num(data.du, 0));
    var progress = clamp(num(data.po, 0), 0, duration > 0 ? duration : num(data.po, 0));
    var volume = num(data.vo, -1);
    var view = {
        mode: 'ready',
        showPlayer: true,
        playing: playing,
        title: String(data.ti || 'Unknown track'),
        artist: String(data.ar || ''),
        device: String(data.dv || ''),
        deviceLine: String(data.dv || 'Spotify'),
        statusText: stale ? 'Stale' : (playing ? 'Playing' : 'Paused'),
        duration: duration,
        durationMs: duration,
        progressAnchor: progress,
        volume: volume,
        // Some Spotify Connect devices report supports_volume=false while still exposing a
        // real volume_percent. Allow the view to try; the vol command is the authority.
        supportsVolume: num(data.xp, 0) === 1 || volume >= 0,
        seekDisabled: !!(x & 16) || duration <= 0,
        anchorAt: nowMs,
        nx: Math.max(0, num(data.nx, 0)),
        stale: stale,
        x: x,
        playLabel: playing ? 'Pause' : 'Resume',
        playDisabled: !!(playing ? (x & 1) : (x & 2)),
        nextDisabled: !!(x & 4),
        prevDisabled: !!(x & 8),
        likeLabel: num(data.lk, -1) === 1 ? 'Liked' : 'Like',
        likeOn: num(data.lk, -1) === 1 ? 0 : 1,
        hintText: stale ? (num(data.nx, 0) > 0 ? 'Stale · retrying' : 'Stale · tap Refresh') : ''
    };
    var interp = interpolate(view, nowMs);
    view.elapsedText = interp.elapsedText;
    view.durationText = interp.durationText;
    view.progressWidth = interp.progressWidth;
    return view;
}

// Applies a compact snapshot d from the phone (or null/invalid -> error view).
function snapshotView(data, nowMs) {
    if (!data || typeof data !== 'object') {
        var bad = errorState('bad');
        return statePanel(bad);
    }
    if (num(data.no, 0) === 1) {
        if (num(data.ad, 0) === 1) {
            return statePanel({ mode: 'ad', title: 'Advertisement', hint: 'Spotify is playing an ad' });
        }
        if (num(data.av, 0) === 0) {
            return statePanel({ mode: 'nodevice', title: 'Open Spotify on a device', hint: 'Tap Devices or Refresh' });
        }
        return statePanel({ mode: 'empty', title: 'Nothing playing', hint: 'Start Spotify on your device' });
    }
    return readyView(data, nowMs);
}

function statePanel(state) {
    return {
        mode: state.mode,
        showPlayer: false,
        title: '',
        artist: '',
        device: '',
        deviceLine: '',
        statusText: '',
        duration: 0,
        durationMs: 0,
        progressAnchor: 0,
        volume: -1,
        supportsVolume: false,
        seekDisabled: true,
        anchorAt: 0,
        nx: 0,
        stale: false,
        x: 0,
        playing: false,
        playLabel: 'Play',
        playDisabled: true,
        nextDisabled: true,
        prevDisabled: true,
        likeLabel: 'Like',
        likeOn: 0,
        hintText: '',
        elapsedText: '0:00',
        durationText: '0:00',
        progressWidth: 0,
        stateTitle: state.title,
        stateHint: state.hint
    };
}

function errorView(code) {
    return statePanel(errorState(code));
}

function interpolate(view, nowMs) {
    if (!view || view.mode !== 'ready') {
        return {
            elapsedMs: 0,
            elapsedText: '0:00',
            durationText: '0:00',
            progressWidth: 0
        };
    }
    var elapsed = view.progressAnchor;
    if (view.playing) {
        elapsed += Math.max(0, nowMs - view.anchorAt);
    }
    if (view.duration > 0) {
        elapsed = clamp(elapsed, 0, view.duration);
    } else {
        elapsed = Math.max(0, elapsed);
    }
    var width = 0;
    if (view.duration > 0) {
        width = Math.floor((elapsed / view.duration) * PROGRESS_WIDTH);
        width = clamp(width, 0, PROGRESS_WIDTH);
    }
    return {
        elapsedMs: elapsed,
        elapsedText: formatTime(elapsed),
        durationText: formatTime(view.duration),
        progressWidth: width
    };
}

// Preview a seek target without moving the stored anchor. The player shows this while the
// slider is being dragged; a single debounced seek command is sent when changes stop.
function progressPercent(view, ms) {
    if (!view || !view.duration || view.duration <= 0) {
        return 0;
    }
    return clamp(Math.floor((num(ms, 0) / view.duration) * 100), 0, 100);
}

function seekTargetMs(view, percent) {
    if (!view || !view.duration || view.duration <= 0) {
        return 0;
    }
    return Math.round((clamp(num(percent, 0), 0, 100) / 100) * view.duration);
}

function seekPreview(view, targetMs) {
    if (!view || view.mode !== 'ready' || view.seekDisabled) {
        return interpolate(view, Date.now());
    }
    var duration = Math.max(0, num(view.duration, 0));
    var elapsed = clamp(num(targetMs, 0), 0, duration > 0 ? duration : num(targetMs, 0));
    var width = 0;
    if (duration > 0) {
        width = Math.floor((elapsed / duration) * PROGRESS_WIDTH);
        width = clamp(width, 0, PROGRESS_WIDTH);
    }
    return {
        elapsedMs: elapsed,
        elapsedText: formatTime(elapsed),
        durationText: formatTime(duration),
        progressWidth: width
    };
}

function trackLabel(name, artist) {
    var title = truncateText(name || 'Unavailable', 28);
    var by = artist ? truncateText(artist, 16) : '';
    if (!by) {
        return title;
    }
    return truncateText(title + ' - ' + by, 38);
}

function pageHasMore(data) {
    return !!(data && num(data.mr, 0) === 1);
}

function pageItems(data) {
    if (!data || !data.it || !data.it.length) {
        return [];
    }
    return data.it.slice(0, 8);
}

function deviceItems(data) {
    if (!data || !data.ds || !data.ds.length) {
        return [];
    }
    return data.ds.slice(0, 5);
}

// Only non-restricted devices with an id can receive commands.
function controllableDevices(data) {
    var list = deviceItems(data);
    var out = [];
    for (var i = 0; i < list.length; i++) {
        if (list[i] && String(list[i].i || '') && Number(list[i].r || 0) !== 1) {
            out.push(list[i]);
        }
    }
    return out;
}

// Distinguishes an empty device list, a Spotify command rejection and a phone timeout.
function idleDeviceState(hasControllable, hasSelection) {
    if (hasSelection) {
        return { title: 'No active playback', hint: 'Next: tap Resume' };
    }
    if (hasControllable) {
        return { title: 'No active playback', hint: 'Choose a device in Devices' };
    }
    return { title: 'Open Spotify on a device', hint: 'Start Spotify on your iPhone' };
}

function commandRejection(code) {
    if (code === 'timeout' || code === 'send' || code === 'net' || code === 'nosession') {
        return { kind: 'timeout', title: 'Disconnected', hint: 'Open HuaSideload on iPhone' };
    }
    if (code === 'nodevice') {
        return { kind: 'spotify', title: 'Playback rejected', hint: 'Device unavailable' };
    }
    var state = errorState(code || 'api');
    return { kind: 'spotify', title: 'Playback rejected', hint: state.title };
}

export default {
    PROGRESS_WIDTH: PROGRESS_WIDTH,
    formatTime: formatTime,
    truncateText: truncateText,
    errorState: errorState,
    errorView: errorView,
    shortError: shortError,
    snapshotView: snapshotView,
    interpolate: interpolate,
    seekPreview: seekPreview,
    progressPercent: progressPercent,
    seekTargetMs: seekTargetMs,
    trackLabel: trackLabel,
    pageHasMore: pageHasMore,
    pageItems: pageItems,
    deviceItems: deviceItems,
    controllableDevices: controllableDevices,
    idleDeviceState: idleDeviceState,
    commandRejection: commandRejection
};
