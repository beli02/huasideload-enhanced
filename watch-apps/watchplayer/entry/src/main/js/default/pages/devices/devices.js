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
        n0: '', n1: '', n2: '', n3: '', n4: '', n5: '',
        show0: false, show1: false, show2: false,
        show3: false, show4: false, show5: false,
        footText: ''
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.loading = false;
        this.devices = [];
        this.awaitingLink = false;
        var that = this;
        try {
            companion.openSession();
            companion.onStatus(function (linked) {
                if (!that.alive) {
                    return;
                }
                if (linked && that.awaitingLink && that.visible && !that.loading) {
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
        this.err = '';
        this.footText = selection.deviceName ? ('Selected: ' + viewLib.truncateText(selection.deviceName, 26)) : 'Selected: Auto';
        if (!this.companionReady) {
            this.showError('Error', 'Could not start companion');
            return;
        }
        try {
            companion.onShow();
            this.loadDevices();
        } catch (e) {
            this.showError('Error', 'Could not load devices');
        }
    },

    onHide() {
        this.visible = false;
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

    showError(title, hint) {
        this.showList = false;
        this.showState = true;
        this.stateTitle = title;
        this.stateHint = hint;
    },

    loadDevices() {
        if (!this.companionReady || !this.visible || this.loading) {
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
                    that.err = viewLib.shortError(code);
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
            this.showError('Open Spotify on a device', 'Start Spotify on your iPhone');
            return;
        }
        var labels = ['Auto (active device)'];
        for (var i = 0; i < devices.length && i < 5; i++) {
            var item = devices[i];
            var name = viewLib.truncateText(item.n || 'Device', 26);
            if (Number(item.a || 0) === 1) {
                name += ' (active)';
            }
            labels.push(name);
        }
        this.n0 = labels.length > 0 ? labels[0] : '';
        this.n1 = labels.length > 1 ? labels[1] : '';
        this.n2 = labels.length > 2 ? labels[2] : '';
        this.n3 = labels.length > 3 ? labels[3] : '';
        this.n4 = labels.length > 4 ? labels[4] : '';
        this.n5 = labels.length > 5 ? labels[5] : '';
        this.show0 = labels.length > 0;
        this.show1 = labels.length > 1;
        this.show2 = labels.length > 2;
        this.show3 = labels.length > 3;
        this.show4 = labels.length > 4;
        this.show5 = labels.length > 5;
        this.showList = true;
        this.showState = false;
        this.awaitingLink = false;
    },

    pickAt(index) {
        if (index === 0) {
            selection.deviceId = '';
            selection.deviceName = '';
        } else {
            var item = this.devices[index - 1];
            if (!item || !item.i) {
                return;
            }
            selection.deviceId = String(item.i);
            selection.deviceName = String(item.n || 'Device');
        }
        this.leave();
    },

    pick0() { this.pickAt(0); },
    pick1() { this.pickAt(1); },
    pick2() { this.pickAt(2); },
    pick3() { this.pickAt(3); },
    pick4() { this.pickAt(4); },
    pick5() { this.pickAt(5); },

    leave() {
        var target = selection.returnUri || 'pages/player/player';
        selection.returnUri = '';
        try {
            router.replace({ uri: target });
        } catch (e) {
            this.showError('Error', 'Could not open player');
        }
    },

    goBack() {
        this.leave();
    },

    doRefresh() {
        if (!this.loading) {
            this.loadDevices();
        }
    }
};
