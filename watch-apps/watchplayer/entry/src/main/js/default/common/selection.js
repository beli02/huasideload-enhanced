// Lite storage caps values below 128 bytes. Keep cross-page state in an app-local
// text file and wait for the write before replacing a page.
var URI = 'internal://app/watchplayer-selection.json';
var IO_TIMEOUT = 1500;
var saving = false;

var file = null;
try {
    file = requireModule('@system.file');
} catch (e) {
    file = null;
}

var selection = {
    id: '',
    name: '',
    off: 0,
    albumId: '',
    albumName: '',
    deviceId: '',
    deviceName: '',
    returnUri: '',
    pendingOp: '',
    pendingArgs: null,
    positions: {},
    noVol: ''
};

function hasOwn(obj, key) {
    return Object.prototype.hasOwnProperty.call(obj, key);
}

function applyRaw(raw) {
    var obj = null;
    try {
        if (typeof raw === 'string' && raw.length > 0) {
            obj = JSON.parse(raw);
        } else if (raw && typeof raw === 'object') {
            obj = raw;
        }
    } catch (e) {
        obj = null;
    }
    selection.id = '';
    selection.name = '';
    selection.off = 0;
    selection.albumId = '';
    selection.albumName = '';
    selection.deviceId = '';
    selection.deviceName = '';
    selection.returnUri = '';
    selection.pendingOp = '';
    selection.pendingArgs = null;
    selection.positions = {};
    selection.noVol = '';
    if (!obj || typeof obj !== 'object') {
        return;
    }
    if (hasOwn(obj, 'id')) { selection.id = String(obj.id || ''); }
    if (hasOwn(obj, 'name')) { selection.name = String(obj.name || ''); }
    if (hasOwn(obj, 'off')) { selection.off = Math.max(0, Number(obj.off) || 0); }
    if (hasOwn(obj, 'albumId')) { selection.albumId = String(obj.albumId || ''); }
    if (hasOwn(obj, 'albumName')) { selection.albumName = String(obj.albumName || ''); }
    if (hasOwn(obj, 'deviceId')) { selection.deviceId = String(obj.deviceId || ''); }
    if (hasOwn(obj, 'deviceName')) { selection.deviceName = String(obj.deviceName || ''); }
    if (hasOwn(obj, 'returnUri')) { selection.returnUri = String(obj.returnUri || ''); }
    if (hasOwn(obj, 'pendingOp')) { selection.pendingOp = String(obj.pendingOp || ''); }
    if (obj.pendingArgs && typeof obj.pendingArgs === 'object') {
        selection.pendingArgs = obj.pendingArgs;
    }
    if (hasOwn(obj, 'noVol')) { selection.noVol = String(obj.noVol || ''); }
    if (obj.positions && typeof obj.positions === 'object') {
        for (var key in obj.positions) {
            if (hasOwn(obj.positions, key)) {
                selection.positions[key] = Math.max(0, Number(obj.positions[key]) || 0);
            }
        }
    }
}

function serialize() {
    return JSON.stringify({
        id: selection.id,
        name: selection.name,
        off: selection.off,
        albumId: selection.albumId,
        albumName: selection.albumName,
        deviceId: selection.deviceId,
        deviceName: selection.deviceName,
        returnUri: selection.returnUri,
        pendingOp: selection.pendingOp,
        pendingArgs: selection.pendingArgs,
        positions: selection.positions,
        noVol: selection.noVol
    });
}

selection.load = function (callback) {
    var finished = false;
    function finish(value) {
        if (finished) {
            return;
        }
        finished = true;
        clearTimeout(timeout);
        if (typeof value === 'string') {
            applyRaw(value);
        }
        if (typeof callback === 'function') {
            callback(selection);
        }
    }
    var timeout = setTimeout(finish, IO_TIMEOUT);
    try {
        if (!file) {
            finish();
            return;
        }
        file.readText({
            uri: URI,
            success: function (result) {
                finish(typeof result === 'string' ? result : result && result.text);
            },
            fail: function () { finish(); }
        });
    } catch (e) {
        finish();
    }
};

selection.save = function (patch, callback) {
    if (saving || !file) {
        if (callback) { callback(false); }
        return;
    }
    var prior = serialize();
    for (var key in patch) {
        if (!hasOwn(patch, key)) {
            continue;
        }
        if (key === 'pendingArgs') {
            selection.pendingArgs = patch.pendingArgs && typeof patch.pendingArgs === 'object' ? patch.pendingArgs : null;
        } else if (key === 'off') {
            selection.off = Math.max(0, Number(patch.off) || 0);
        } else if (key === 'noVol') {
            selection.noVol = String(patch.noVol || '');
        } else if (key === 'positions' && patch.positions && typeof patch.positions === 'object') {
            for (var posKey in patch.positions) {
                if (hasOwn(patch.positions, posKey)) {
                    selection.positions[posKey] = Math.max(0, Number(patch.positions[posKey]) || 0);
                }
            }
        } else if (key === 'id' || key === 'name' || key === 'albumId' || key === 'albumName' ||
                   key === 'deviceId' || key === 'deviceName' || key === 'returnUri' || key === 'pendingOp') {
            selection[key] = String(patch[key] || '');
        }
    }
    saving = true;
    var finished = false;
    function finish(ok) {
        if (finished) {
            return;
        }
        finished = true;
        saving = false;
        clearTimeout(timeout);
        if (!ok) {
            applyRaw(prior);
        }
        if (callback) { callback(ok); }
    }
    var timeout = setTimeout(function () { finish(false); }, IO_TIMEOUT);
    try {
        file.writeText({
            uri: URI,
            text: serialize(),
            success: function () { finish(true); },
            fail: function () { finish(false); }
        });
    } catch (e) {
        finish(false);
    }
};

selection.getPosition = function (key, fallback) {
    var value = selection.positions[key];
    if (value === undefined) {
        return fallback || 0;
    }
    return Math.max(0, Number(value) || 0);
};

selection.setPosition = function (key, value) {
    selection.positions[key] = Math.max(0, Number(value) || 0);
};

selection.setNoVol = function (deviceID) {
    selection.noVol = String(deviceID || '');
};

selection.navigate = function (router, uri, patch, onError) {
    if (saving) {
        return;
    }
    selection.save(patch, function (ok) {
        if (!ok) {
            onError('Could not save selection');
            return;
        }
        try {
            router.replace({ uri: uri });
        } catch (e) {
            onError('Navigation error');
        }
    });
};

export default selection;
