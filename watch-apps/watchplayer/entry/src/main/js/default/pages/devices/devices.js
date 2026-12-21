import router from '@system.router';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

export default {
    data: {
        err: '',
        showList: false,
        showState: true,
        stateTitle: 'Loading',
        stateHint: 'Loading Spotify devices',
        n0: '', n1: '', n2: '', n3: '',
        show0: false, show1: false, show2: false, show3: false,
        showNav: false,
        prevColor: '#555555',
        nextColor: '#555555',
        pageLabel: 'Page 1',
        footText: ''
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.loading = false;
        this.busy = false;
        this.devices = [];
        this.rows = [];
        this.pageOff = 0;
        this.awaitingLink = false;
        var that = this;
        try {
            companion.openSession();
            companion.onStatus(function (linked) {
                if (!that.alive) {
                    return;
                }
                if (linked && that.awaitingLink && that.visible && !that.loading && !that.busy) {
                    that.awaitingLink = false;
                    that.loadDevices();
                }
            });
            companion.start(function () {});
            this.companionReady = true;
        } catch (e) {
            this.showError('Error', 'Could not start companion');
        }
    },

    onShow() {
        this.visible = true;
        this.busy = false;
        this.err = '';
        var that = this;
        selection.load(function () {
            if (!that.alive || !that.visible) {
                return;
            }
            that.pageOff = selection.getPosition('devices', 0);
            that.updateFoot();
            if (!that.companionReady) {
                that.showError('Error', 'Could not start companion');
                return;
            }
            try {
                companion.onShow();
                that.loadDevices();
            } catch (e) {
                that.showError('Error', 'Could not load devices');
            }
        });
    },

    onHide() {
        this.visible = false;
        this.busy = false;
        try {
            companion.onHide();
        } catch (e) {
            // Ignore cleanup errors.
        }
    },

    onDestroy() {
        this.alive = false;
        this.visible = false;
        try {
            companion.onHide();
            companion.end();
        } catch (e) {
            // Ignore cleanup errors.
        }
    },

    updateFoot() {
        if (selection.deviceName) {
            this.footText = 'Selected: ' + viewLib.truncateText(selection.deviceName, 24);
        } else if (selection.pendingOp) {
            this.footText = 'Choose a device to continue';
        } else {
            this.footText = 'Selected: Auto';
        }
    },

    showError(title, hint) {
        this.showList = false;
        this.showState = true;
        this.showNav = false;
        this.stateTitle = title;
        this.stateHint = hint;
    },

    loadDevices() {
        if (!this.companionReady || !this.visible || this.loading || this.busy) {
            return;
        }
        this.loading = true;
        this.err = '';
        this.showList = false;
        this.showState = true;
        this.stateTitle = 'Loading';
        this.stateHint = 'Loading Spotify devices';
        var that = this;
        try {
            companion.request('sp', 'devices', {}, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                that.loading = false;
                if (result && result.ok === 1 && result.d) {
                    that.applyDevices(result.d);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded reads.
                } else {
                    var code = (result && result.e) || 'api';
                    var state = viewLib.errorView(code);
                    that.showError(state.stateTitle, state.stateHint);
                    that.err = (code === 'timeout' || code === 'send' || code === 'net') ? 'Phone timeout' : viewLib.shortError(code);
                    that.awaitingLink = (state.mode === 'offline');
                }
            }, { budget: 6000, priority: 1 });
        } catch (e) {
            this.loading = false;
            this.showError('Error', 'Tap Refresh');
        }
    },

    applyDevices(data) {
        var devices = viewLib.controllableDevices(data);
        this.devices = devices;
        if (devices.length === 0) {
            // Empty device list: distinct from command rejection and phone timeout.
            this.showError('Open Spotify on a device', 'Start Spotify on your iPhone');
            this.err = '';
            return;
        }
        var rows = [{ auto: true, n: 'Auto (active device)' }];
        for (var i = 0; i < devices.length && i < 5; i++) {
            var item = devices[i];
            var name = viewLib.truncateText(item.n || 'Device', 26);
            if (Number(item.a || 0) === 1) {
                name += ' (active)';
            }
            rows.push({ i: String(item.i || ''), n: name });
        }
        this.rows = rows;
        this.showList = true;
        this.showState = false;
        this.awaitingLink = false;
        this.err = '';
        this.renderPage(this.pageOff);
        this.updateFoot();
    },

    renderPage(offset) {
        var pageSize = 4;
        var maxStart = this.rows.length <= pageSize
            ? 0
            : Math.floor((this.rows.length - 1) / pageSize) * pageSize;
        var start = Math.max(0, Math.min(Number(offset) || 0, maxStart));
        this.pageOff = start;
        var labels = [];
        for (var i = 0; i < pageSize; i++) {
            var row = this.rows[start + i];
            labels.push(row ? row.n : '');
        }
        this.n0 = labels[0] || '';
        this.n1 = labels[1] || '';
        this.n2 = labels[2] || '';
        this.n3 = labels[3] || '';
        this.show0 = !!labels[0];
        this.show1 = !!labels[1];
        this.show2 = !!labels[2];
        this.show3 = !!labels[3];
        this.showNav = this.rows.length > pageSize;
        this.prevColor = start > 0 ? '#ffffff' : '#555555';
        this.nextColor = start + pageSize < this.rows.length ? '#ffffff' : '#555555';
        this.pageLabel = 'Page ' + (Math.floor(start / pageSize) + 1);
        selection.setPosition('devices', start);
    },

    pickAt(index) {
        if (this.busy) {
            return;
        }
        var row = this.rows[this.pageOff + index];
        if (!row) {
            return;
        }
        var nextId = '';
        var nextName = '';
        if (!row.auto) {
            if (!row.i) {
                return;
            }
            nextId = String(row.i);
            nextName = String(row.n || 'Device');
        }
        var target = selection.returnUri || 'pages/player/player';
        var pendingOp = selection.pendingOp || '';
        var pendingArgs = selection.pendingArgs;
        this.busy = true;
        var that = this;
        selection.save({ deviceId: nextId, deviceName: nextName }, function (ok) {
            if (!that.alive || !that.visible) {
                return;
            }
            that.busy = false;
            if (!ok) {
                that.err = 'Could not save device';
                return;
            }
            that.updateFoot();
            if (pendingOp) {
                that.executePending(target, pendingOp, pendingArgs, nextId);
            } else {
                that.leave(target);
            }
        });
    },

    executePending(target, op, baseArgs, deviceId) {
        if (!this.companionReady) {
            this.leave(target);
            return;
        }
        this.busy = true;
        this.err = '';
        this.footText = 'Selected: ' + viewLib.truncateText(selection.deviceName || 'Auto', 20) + ' - starting...';
        var args = {};
        if (baseArgs && typeof baseArgs === 'object') {
            for (var key in baseArgs) {
                if (Object.prototype.hasOwnProperty.call(baseArgs, key) && key !== 'd') {
                    args[key] = baseArgs[key];
                }
            }
        }
        if (deviceId) {
            args.d = deviceId;
        }
        var that = this;
        try {
            companion.command('sp', op, args, function (result) {
                if (!that.alive) {
                    return;
                }
                that.busy = false;
                if (!that.visible) {
                    return;
                }
                if (result && result.ok === 1) {
                    selection.navigate(router, 'pages/player/player', {
                        pendingOp: '', pendingArgs: null, returnUri: ''
                    }, function (error) {
                        that.showError('Error', error);
                    });
                    return;
                }
                if (result && result.e === 'canceled') {
                    that.updateFoot();
                    return;
                }
                var code = (result && result.e) || 'api';
                var rej = viewLib.commandRejection(code);
                if (rej.kind === 'timeout') {
                    // Phone timeout: distinct from an empty device list and Spotify rejection.
                    that.showError(rej.title, rej.hint);
                    that.err = 'Phone timeout';
                    that.awaitingLink = true;
                    return;
                }
                // Spotify command rejection: keep the device list + pending intent for retry.
                that.showList = true;
                that.showState = false;
                that.err = rej.title + ': ' + rej.hint;
                that.footText = 'Selected: ' + viewLib.truncateText(selection.deviceName || 'Auto', 18) + ' - try another';
                that.awaitingLink = false;
            }, { budget: 8000 });
        } catch (e) {
            this.busy = false;
            this.showError('Error', 'Tap Refresh');
        }
    },

    pick0() { this.pickAt(0); },
    pick1() { this.pickAt(1); },
    pick2() { this.pickAt(2); },
    pick3() { this.pickAt(3); },
    pick4() { this.pickAt(4); },

    leave(target) {
        var uri = target || 'pages/player/player';
        try {
            router.replace({ uri: uri });
        } catch (e) {
            this.showError('Error', 'Could not open page');
        }
    },

    onSwipe(event) {
        if (event && event.direction === 'right') {
            this.goBack();
        }
    },

    goBack() {
        var target = selection.returnUri || 'pages/player/player';
        var that = this;
        selection.navigate(router, target, {
            returnUri: '', pendingOp: '', pendingArgs: null
        }, function (error) {
            that.err = error;
        });
    },

    doPrev() {
        if (!this.loading && !this.busy && this.pageOff >= 4) {
            this.renderPage(this.pageOff - 4);
        }
    },

    doNext() {
        if (!this.loading && !this.busy && this.pageOff + 4 < this.rows.length) {
            this.renderPage(this.pageOff + 4);
        }
    },

    doRefresh() {
        if (!this.loading && !this.busy) {
            this.loadDevices();
        }
    }
};
