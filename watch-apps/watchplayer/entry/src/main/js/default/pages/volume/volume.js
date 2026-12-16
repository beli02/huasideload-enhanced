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
        stateHint: 'Reading Spotify volume'
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.busy = false;
        this.view = null;
        this.lastConfirmed = -1;
        this.volumeTimer = null;
        this.focusTimer = null;
        this.crownFocused = false;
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
        this.err = '';
        this.showState = true;
        this.stateTitle = 'Loading';
        this.stateHint = 'Reading Spotify volume';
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
            that.readState();
        });
    },

    onHide() {
        this.visible = false;
        this.busy = false;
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
        if (!this.visible || this.sliderDisabled || this.crownFocused) {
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

    readState() {
        if (!this.companionReady || !this.visible) {
            return;
        }
        var that = this;
        try {
            companion.request('sp', 'state', {}, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                if (result && result.ok === 1 && result.d) {
                    that.applySnapshot(result.d);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded reads.
                } else {
                    var view = viewLib.errorView((result && result.e) || 'api');
                    that.showError(view.stateTitle, view.stateHint);
                }
            }, { budget: 6000, priority: 1 });
        } catch (e) {
            this.showError('Error', 'Tap Refresh');
        }
    },

    applySnapshot(data) {
        var view = viewLib.snapshotView(data, Date.now());
        this.view = view;
        if (view.mode !== 'ready') {
            this.showError(view.stateTitle || 'No playback', view.stateHint || 'Start Spotify on the iPhone');
            return;
        }
        this.showState = false;
        this.showControls = true;
        this.err = '';
        this.deviceLine = selection.deviceName
            ? ('Selected: ' + viewLib.truncateText(selection.deviceName, 24))
            : viewLib.truncateText(view.device || 'Spotify', 30);
        if (!view.supportsVolume) {
            this.sliderDisabled = true;
            this.volumeText = '--';
            this.hint = 'Volume is not supported on this device';
            this.releaseCrown();
            return;
        }
        this.sliderDisabled = false;
        this.volume = view.volume >= 0 ? view.volume : 0;
        this.volumeText = String(this.volume) + '%';
        this.lastConfirmed = this.volume;
        this.hint = 'Turn the crown or drag the slider';
        var that = this;
        this.clearTimers();
        this.focusTimer = setTimeout(function () { that.focusCrown(); }, 150);
    },

    onVolumeChange(event) {
        var next = sliderNumber(event);
        if (next === null || isNaN(next) || this.sliderDisabled || this.busy) {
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
        if (!this.visible || this.busy || this.sliderDisabled || !this.companionReady) {
            return;
        }
        var next = Math.max(0, Math.min(100, Math.round(Number(this.volume) || 0)));
        if (next === this.lastConfirmed) {
            return;
        }
        this.busy = true;
        this.err = '';
        var args = { v: next };
        if (selection.deviceId) {
            args.d = selection.deviceId;
        }
        var that = this;
        try {
            companion.command('sp', 'vol', args, function (result) {
                if (!that.alive) {
                    return;
                }
                that.busy = false;
                if (!that.visible) {
                    return;
                }
                if (result && result.ok === 1 && result.d) {
                    that.applySnapshot(result.d);
                    return;
                }
                if (result && result.e === 'canceled') {
                    that.restoreVolume();
                    return;
                }
                var code = (result && result.e) || 'api';
                that.restoreVolume();
                if (code === 'novol') {
                    that.sliderDisabled = true;
                    that.volumeText = '--';
                    that.hint = 'Volume is not supported on this device';
                    that.releaseCrown();
                    return;
                }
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

    restoreVolume() {
        if (!this.view || this.view.mode !== 'ready') {
            return;
        }
        this.volume = this.view.volume >= 0 ? this.view.volume : 0;
        this.volumeText = this.view.supportsVolume ? (String(this.volume) + '%') : '--';
        this.lastConfirmed = this.volume;
    },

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
