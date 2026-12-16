// JSON messaging with HuaSideload on the iPhone (a trimmed-down Huawei Wear Engine client).
// Mirrors the verified upstream sample (huawei-watch-sideload-ios/watch-apps/sample/common/bridge.js)
// with the phone bundle ID and fingerprint baked in for this project.
//
// Important:
//  - '@system.wearengine' does not exist in the OpenHarmony compiler; importing it crashes the app at launch.
//    So it is loaded at runtime with requireModule, falling back to FeatureAbility.
//  - Starting the connection on the app's first page right at launch freezes the watch: show a plain
//    splash page first (pages/index), then call start() on the real page.
//  - Keep each message under ~1 KB.
var PHONE_PACKAGE = 'com.example.huasideload';   // must match the iPhone app's bundle ID
var PHONE_FINGERPRINT = 'CA612C488CBB19EE1601EAFFFE084ED6AC674AF264A861D9101CF1A3A191693E';   // WatchAppBridge.phoneFingerprint
var STEP_DELAY = 50;
var MAX_QUEUE = 8;

var wearengine = null;
var api = null;
var ready = false;
var starting = false;
var listener = null;
var queue = [];
var startReports = [];

function noop() {}

function safeCall(fn, value) {
    if (!fn) {
        return;
    }
    try {
        fn(value);
    } catch (e) {
        // A page callback must never break the bridge.
    }
}

function receive(data) {
    if (!data || data.isRegister || data.isFileType || !listener) {
        return;
    }
    var message;
    try {
        message = JSON.parse(typeof data === 'string' ? data : data.message);
    } catch (e) {
        return;
    }
    if (message && message.t) {
        try {
            listener(message);
        } catch (e) {
            // A listener error must never stop future messages.
        }
    }
}

function later(fn) {
    setTimeout(fn, STEP_DELAY);
}

function notifyStart(problem, fatal) {
    if (fatal) {
        starting = false;
    }
    var reports = startReports;
    if (fatal) {
        startReports = [];
    }
    for (var i = 0; i < reports.length; i++) {
        safeCall(reports[i], problem);
    }
}

function deliver(item) {
    try {
        api.sendMsg({
            deviceId: 'remote',
            bundleName: PHONE_PACKAGE,
            abilityName: '',
            message: JSON.stringify(item.message),
            success: function () {
                if (item.done) {
                    var done = item.done;
                    item.done = null;
                    safeCall(done, true);
                }
            },
            fail: function () {
                if (item.done) {
                    var done = item.done;
                    item.done = null;
                    safeCall(done, false);
                }
            }
        });
    } catch (e) {
        if (item.done) {
            var done = item.done;
            item.done = null;
            safeCall(done, false);
        }
    }
}

// Short pauses between the steps: the screen is drawn first, and if the watch hangs in a call you can see which one
function start(report) {
    report = report || noop;
    if (ready) {
        safeCall(report, '');
        return;
    }
    if (starting) {
        if (startReports.length < 4) {
            startReports.push(report);
        } else {
            safeCall(report, 'starting');
        }
        return;
    }
    starting = true;
    startReports = [report];
    later(function () {
        try {
            wearengine = requireModule('@system.wearengine');
        } catch (e) {
            wearengine = null;
        }
        var version = 0;
        if (wearengine && wearengine.getWearEngineVersion) {
            try {
                wearengine.getWearEngineVersion({
                    sdkVersion: '3',
                    complete: function (text) {
                        var parts = String(text || '').split('.');
                        version = parseInt(parts[parts.length - 1], 10) || 0;
                    }
                });
            } catch (e) {
                notifyStart('version unknown', false);
            }
        }
        later(function () {
            if (wearengine && wearengine.setPackageName) {
                try {
                    wearengine.setPackageName({ appName: PHONE_PACKAGE, complete: noop, fail: noop });
                    wearengine.setFingerprint({ appName: PHONE_PACKAGE, appCert: PHONE_FINGERPRINT, complete: noop, fail: noop });
                } catch (e) {
                    notifyStart('could not set package', false);
                }
            }
            later(function () {
                api = version >= 401 && wearengine ? wearengine : (typeof FeatureAbility !== 'undefined' ? FeatureAbility : wearengine);
                if (!api) {
                    notifyStart('no messaging API', true);
                    return;
                }
                try {
                    api.subscribeMsg({ success: receive, fail: noop });
                } catch (e) {
                    notifyStart('cannot subscribe', true);
                    return;
                }
                ready = true;
                starting = false;
                var pending = queue;
                queue = [];
                for (var i = 0; i < pending.length; i++) {
                    deliver(pending[i]);
                }
                notifyStart('', true);
            });
        });
    });
}

export default {
    start: start,
    listen: function (fn) {
        listener = fn;
    },
    isReady: function () {
        return ready;
    },
    send: function (message, done) {
        if (ready) {
            deliver({ message: message, done: done });
        } else if (queue.length < MAX_QUEUE) {
            queue.push({ message: message, done: done });
        } else {
            safeCall(done, false);
        }
    }
};
