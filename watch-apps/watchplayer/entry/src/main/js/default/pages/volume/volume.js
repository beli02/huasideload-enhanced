import router from '@system.router';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

function sliderNumber(event) {
    if (event === null || event === undefined) {
        return null;
    }
    if (typeof event === 'number') {
        return event;
    }
    if (event.value !== undefined && event.value !== null) {
        return Number(event.value);
    }
    if (event.progress !== undefined && event.progress !== null) {
        return Number(event.progress);
    }
    return null;
}

function shortLocalError(code) {
    if (code === 'disabled') { return 'Enable in HuaSideload'; }
    if (code === 'denied') { return 'Approve in HuaSideload'; }
    if (code === 'unverified') { return 'Verify app in HuaSideload'; }
    if (code === 'volfail') { return 'No volume change'; }
    if (code === 'novol') { return 'No audio route'; }
    if (code === 'timeout' || code === 'send' || code === 'net') { return 'Disconnected'; }
    return viewLib.shortError(code || 'api');
}

export default {
    data: {
        deviceLine: 'Spotify',
        volume: 0,
        volumeText: '--',
        sliderDisabled: true,
        hint: 'Turn the crown to change volume',
        err: '',
        showState: true,
        showControls: false,
        stateTitle: 'Loading',
        stateHint: 'Reading Spotify volume',
        localShown: false,
        localText: '',
        localColor: '#ffffff'
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.busy = false;
        this.localBusy = false;
        this.view = null;
        this.lastConfirmed = -1;
        this.volumeTimer = null;
        this.focusTimer = null;
        this.crownFocused = false;
        this.volumeBlocked = false;
        this.spotifyDeviceId = '';
        this.epoch = 0;
        var that = this;
        try {
            companion.openSession();
            companion.start(function () {});
            this.companionReady = true;
        } catch (e) {
            this.showError('Error', 'Could not start companion');
        }
    },

    onShow() {
        this.visible = true;
        this.epoch += 1;
        this.busy = false;
        this.localBusy = false;
        this.err = '';
        this.showState = true;
        this.showControls = false;
        this.stateTitle = 'Loading';
        this.stateHint = 'Reading Spotify volume';
        this.localShown = false;
        var that = this;
        selection.load(function () {
            if (!that.alive || !that.visible) {
                return;
            }
            that.deviceLine = selection.deviceName
                ? ('Selected: ' + viewLib.truncateText(selection.deviceName, 24))
                : 'Auto device';
            if (!that.companionReady) {
                that.showError('Error', 'Could not start companion');
                return;
            }
            try {
                companion.onShow();
            } catch (e) {
                // Ignore lifecycle errors.
            }
            that.readVolumeState();
            that.readLocalState();
        });
    },

    onHide() {
        this.visible = false;
        this.busy = false;
        this.localBusy = false;
        this.epoch += 1;
        this.clearTimers();
        this.releaseCrown();
        try {
            companion.onHide();
        } catch (e) {
            // Ignore cleanup errors.
        }
    },

    onDestroy() {
        this.alive = false;
        this.visible = false;
        this.epoch += 1;
        this.clearTimers();
        this.releaseCrown();
        try {
            companion.onHide();
            companion.end();
        } catch (e) {
            // Ignore cleanup errors.
        }
        this.view = null;
    },

    clearTimers() {
        if (this.volumeTimer) {
            clearTimeout(this.volumeTimer);
            this.volumeTimer = null;
        }
        if (this.focusTimer) {
            clearTimeout(this.focusTimer);
            this.focusTimer = null;
        }
    },

    focusCrown() {
        if (!this.visible || this.sliderDisabled || this.volumeBlocked || this.crownFocused) {
            return;
        }
        var slider = this.$refs && this.$refs.volumeSlider;
        if (!slider) {
            return;
        }
        try {
            if (typeof slider.rotation === 'function') {
                slider.rotation({ focus: true });
                this.crownFocused = true;
            } else if (typeof slider.focus === 'function') {
                slider.focus({ focus: true });
                this.crownFocused = true;
            }
        } catch (e) {
            this.hint = 'Touch the slider to change volume';
        }
    },

    releaseCrown() {
        this.crownFocused = false;
        var slider = this.$refs && this.$refs.volumeSlider;
        if (!slider) {
            return;
        }
        try {
            if (typeof slider.rotation === 'function') {
                slider.rotation({ focus: false });
            } else if (typeof slider.focus === 'function') {
                slider.focus({ focus: false });
            }
        } catch (e) {
            // Focus cleanup is best-effort.
        }
    },

    readVolumeState() {
        if (!this.companionReady || !this.visible) {
            return;
        }
        // A device latched on the watch is not retried after refresh/reopen. Another
        // Connect device has a different key and remains eligible.
        if (selection.deviceId && selection.noVol === selection.deviceId) {
            this.spotifyDeviceId = selection.deviceId;
            this.showSpotifyBlocked('Spotify cannot control this device\'s volume',
                                    'This Connect device disallows volume');
            return;
        }
        var token = this.epoch;
        var args = selection.deviceId ? { d: selection.deviceId } : {};
        var that = this;
        try {
            companion.request('sp', 'volstate', args, function (result) {
                if (!that.alive || !that.visible || that.epoch !== token) {
                    return;
                }
                if (result && result.ok === 1 && result.d) {
                    that.applyVolumeState(result.d);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded reads.
                } else {
                    var code = (result && result.e) || 'api';
                    if (code === 'nodevice') {
                        that.showSpotifyBlocked('No active playback', 'Start Spotify on a device');
                    } else {
                        var view = viewLib.errorView(code);
                        that.showSpotifyBlocked(view.stateTitle, view.stateHint);
                    }
                }
            }, { budget: 6000, priority: 1 });
        } catch (e) {
            this.showSpotifyBlocked('Error', 'Tap Refresh');
        }
    },

    applyVolumeState(data) {
        this.spotifyDeviceId = String(data.di || '');
        this.deviceLine = selection.deviceName
            ? ('Selected: ' + viewLib.truncateText(selection.deviceName, 24))
            : viewLib.truncateText(data.dn || 'Spotify', 30);
        var key = this.spotifyDeviceId || selection.deviceId || 'auto';
        if (Number(data.la || 0) === 1 || selection.noVol === key) {
            selection.setNoVol(key);
            selection.save({});
            this.showSpotifyBlocked('Spotify cannot control this device\'s volume',
                                    'This Connect device disallows volume');
            return;
        }
        if (Number(data.xp || 0) !== 1) {
            this.showSpotifyBlocked('Volume not available', 'Spotify cannot control this device');
            return;
        }
        this.volumeBlocked = false;
        this.showState = false;
        this.showControls = true;
        this.err = '';
        this.volume = Math.max(0, Math.min(100, Number(data.vo) || 0));
        this.volumeText = String(this.volume) + '%';
        this.lastConfirmed = this.volume;
        this.sliderDisabled = false;
        this.hint = 'Turn the crown or drag the slider';
        var that = this;
        this.clearTimers();
        this.focusTimer = setTimeout(function () { that.focusCrown(); }, 150);
    },

    showSpotifyBlocked(title, hint) {
        this.volumeBlocked = true;
        this.showControls = false;
        this.showState = true;
        this.stateTitle = title;
        this.stateHint = hint;
        this.sliderDisabled = true;
        this.clearTimers();
        this.releaseCrown();
    },

    onVolumeChange(event) {
        var next = sliderNumber(event);
        if (next === null || isNaN(next) || this.sliderDisabled || this.volumeBlocked || this.busy) {
            return;
        }
        next = Math.max(0, Math.min(100, Math.round(next)));
        this.volume = next;
        this.volumeText = String(next) + '%';
        this.err = '';
        var that = this;
        if (this.volumeTimer) {
            clearTimeout(this.volumeTimer);
        }
        this.volumeTimer = setTimeout(function () {
            that.volumeTimer = null;
            that.sendVolume();
        }, 320);
    },

    sendVolume() {
        if (!this.visible || this.busy || this.volumeBlocked ||
            this.sliderDisabled || !this.companionReady) {
            return;
        }
        var next = Math.max(0, Math.min(100, Math.round(Number(this.volume) || 0)));
        if (next === this.lastConfirmed) {
            return;
        }
        var targetId = this.spotifyDeviceId || selection.deviceId;
        var args = { v: next };
        if (targetId) {
            args.d = targetId;
        }
        this.busy = true;
        this.err = '';
        var token = this.epoch;
        var that = this;
        try {
            companion.command('sp', 'vol', args, function (result) {
                if (!that.alive || !that.visible || that.epoch !== token) {
                    return;
                }
                that.busy = false;
                if (result && result.ok === 1 && result.d) {
                    // `vol` returns a playback snapshot; refresh only the displayed volume.
                    that.volume = Math.max(0, Math.min(100, Number(result.d.vo) || 0));
                    that.volumeText = String(that.volume) + '%';
                    that.lastConfirmed = that.volume;
                    that.err = '';
                    that.hint = 'Turn the crown or drag the slider';
                    return;
                }
                if (result && result.e === 'canceled') {
                    that.restoreVolume();
                    return;
                }
                var code = (result && result.e) || 'api';
                if (code === 'novol') {
                    that.latchRejectedDevice(targetId);
                    return;
                }
                that.restoreVolume();
                that.err = (code === 'timeout' || code === 'send' || code === 'net')
                    ? 'Disconnected'
                    : viewLib.shortError(code);
                that.hint = 'Volume unchanged';
            }, { budget: 8000 });
        } catch (e) {
            this.busy = false;
            this.restoreVolume();
            this.err = 'Volume unchanged';
        }
    },

    latchRejectedDevice(deviceId) {
        this.volumeBlocked = true;
        this.busy = false;
        var key = deviceId || selection.deviceId || 'auto';
        selection.setNoVol(key);
        selection.save({});
        this.showSpotifyBlocked('Spotify cannot control this device\'s volume',
                                'The rejection is latched for this device');
    },

    restoreVolume() {
        this.volume = this.lastConfirmed >= 0 ? this.lastConfirmed : 0;
        this.volumeText = String(this.volume) + '%';
    },

    // Local iPhone media volume is a separate opt-in probe. It never runs because of a
    // Spotify error; only an explicit tap sends `mv/step`.
    readLocalState() {
        if (!this.companionReady || !this.visible) {
            return;
        }
        var token = this.epoch;
        var that = this;
        try {
            companion.request('mv', 'state', {}, function (result) {
                if (!that.alive || !that.visible || that.epoch !== token) {
                    return;
                }
                if (result && result.ok === 1 && result.d && Number(result.d.xp || 0) === 1) {
                    that.localShown = true;
                    that.localColor = '#ffffff';
                    that.localText = 'Ready · ' + viewLib.truncateText(result.d.rt || 'route', 34) +
                        ' · ' + (Number(result.d.vo) || 0) + '%';
                } else {
                    that.localShown = false;
                }
            }, { budget: 4000, priority: 1 });
        } catch (e) {
            this.localShown = false;
        }
    },

    localStep(direction) {
        if (this.localBusy || !this.visible || !this.companionReady) {
            return;
        }
        this.localBusy = true;
        this.localColor = '#7a7a7a';
        this.localText = 'Sending one step...';
        var token = this.epoch;
        var that = this;
        try {
            companion.command('mv', 'step', { d: direction }, function (result) {
                if (!that.alive || !that.visible || that.epoch !== token) {
                    return;
                }
                that.localBusy = false;
                that.localColor = '#ffffff';
                if (result && result.ok === 1 && result.d) {
                    var applied = Number(result.d.ap || 0) === 1;
                    that.localText = (applied ? 'iPhone ' : 'No change · ') +
                        (Number(result.d.bf) || 0) + '% -> ' + (Number(result.d.af) || 0) + '%';
                    return;
                }
                var code = (result && result.e) || 'api';
                that.localText = shortLocalError(code);
            }, { budget: 8000 });
        } catch (e) {
            this.localBusy = false;
            this.localText = 'Could not send';
        }
    },

    localUp() { this.localStep(1); },
    localDown() { this.localStep(-1); },

    showError(title, hint) {
        this.showState = true;
        this.showControls = false;
        this.stateTitle = title;
        this.stateHint = hint;
        this.sliderDisabled = true;
        this.releaseCrown();
    },

    doRefresh() {
        if (!this.busy) {
            this.onShow();
        }
    },

    goBack() {
        this.clearTimers();
        this.releaseCrown();
        try {
            router.replace({ uri: 'pages/player/player' });
        } catch (e) {
            this.err = 'Navigation error';
        }
    }
};
