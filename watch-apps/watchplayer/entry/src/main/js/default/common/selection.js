// Cross-page in-app selection persisted in Lite storage (each FA page has its own JS
// module runtime, so plain module state does not survive router.replace). Small JSON
// string only; never contains tokens or secrets.
var KEY = 'wpSel';

var storage = null;
try {
    storage = requireModule('@system.storage');
} catch (e) {
    storage = null;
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
    pendingArgs: null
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
        pendingArgs: selection.pendingArgs
    });
}

selection.load = function (callback) {
    var finished = false;
    function finish(value) {
        if (finished) {
            return;
        }
        finished = true;
        applyRaw(value);
        if (typeof callback === 'function') {
            callback(selection);
        }
    }
    if (!storage || typeof storage.get !== 'function') {
        finish('');
        return;
    }
    try {
        storage.get({
            key: KEY,
            default: '',
            success: function (value) {
                finish(value);
            },
            fail: function () {
                finish('');
            }
        });
        // Do not hang the UI if the platform never invokes a storage callback.
        setTimeout(function () {
            finish('');
        }, 120);
    } catch (e) {
        finish('');
    }
};

selection.save = function (patch) {
    patch = patch || {};
    for (var key in patch) {
        if (!hasOwn(patch, key)) {
            continue;
        }
        if (key === 'pendingArgs') {
            selection.pendingArgs = patch.pendingArgs && typeof patch.pendingArgs === 'object' ? patch.pendingArgs : null;
        } else if (key === 'off') {
            selection.off = Math.max(0, Number(patch.off) || 0);
        } else if (key === 'id' || key === 'name' || key === 'albumId' || key === 'albumName' ||
                   key === 'deviceId' || key === 'deviceName' || key === 'returnUri' || key === 'pendingOp') {
            selection[key] = String(patch[key] || '');
        }
    }
    if (storage && typeof storage.set === 'function') {
        try {
            storage.set({ key: KEY, value: serialize() });
        } catch (e) {
            // Keep the in-page selection even if storage is unavailable.
        }
    }
    return selection;
};

export default selection;
