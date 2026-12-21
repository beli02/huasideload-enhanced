import router from '@system.router';
import app from '@system.app';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

function textOf(e) {
    if (!e) {
        return 'unknown';
    }
    if (e.message) {
        return String(e.message);
    }
    return String(e);
}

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
        linkText: 'HuaSideload',
        linkColor: '#1db954',
        err: '',
        showPlayer: false,
        showState: true,
        showResume: false,
        showSelected: false,
        stateSelected: '',
        stateButtonsWidth: 234,
        stateTitle: 'Loading',
        stateHint: 'Contacting HuaSideload',
        title: '',
        artist: '',
        deviceLine: '',
        statusText: '',
        statusColor: '#1db954',
        elapsedText: '0:00',
        durationText: '0:00',
        progressWidth: 0,
        durationMs: 0,
        seekValue: 0,
        seekDisabled: true,
        playLabel: 'Resume',
        playBg: '#2a2a2a',
        playFg: '#7a7a7a',
        prevColor: '#555555',
        nextColor: '#555555',
        likeLabel: 'Like',
        likeColor: '#555555',
        hintText: '',
        localShown: false,
        localVolume: 0,
        localVolumeText: ''
    },

    onInit() {
        this.alive = true;
        this.companionReady = false;
        this.visible = false;
        this.busy = false;
        this.awaitingLink = false;
        this.devicesChecking = false;
        this.view = null;
        this.progressTimer = null;
        this.draggingSeek = false;
        this.seekTimer = null;
        this.seekInFlight = false;
        this.seekTargetMs = 0;
        this.localVolumeBusy = false;
        this.localVolumeTimer = null;
        this.localVolumeConfirmed = 0;
        this.localVolumeReadInFlight = false;
        var that = this;
        try {
            companion.openSession();
            companion.onStatus(function (linked) {
                if (!that.alive) {
                    return;
                }
                that.onLinkStatus(!!linked);
            });
            companion.start(function (problem) {
                if (!that.alive) {
                    return;
                }
                if (problem) {
                    that.updateLink(false);
                    that.err = 'link: ' + problem;
                    if (!that.view) {
                        that.applyError('timeout', 'enter');
                    }
                } else {
                    that.updateLink(true);
                }
            });
            this.companionReady = true;
            this.linkColor = '#1db954';
        } catch (e) {
            this.companionReady = false;
            this.setError('init', e);
        }
    },

    onShow() {
        this.visible = true;
        this.busy = false;
        this.err = '';
        var that = this;
        // Each watch page has its own module runtime; reload persisted selection first.
        selection.load(function () {
            if (!that.alive || !that.visible) {
                return;
            }
            that.updateResumeButton();
            if (!that.companionReady) {
                that.applyError('timeout', 'enter');
                return;
            }
            try {
                companion.onShow();
                that.updateLink(companion.status().linked);
                if (!that.view || that.view.mode !== 'ready') {
                    that.showLoading();
                }
                that.enter();
                that.restartProgressTimer();
                that.readLocalVolume();
            } catch (e) {
                that.setError('show', e);
            }
        });
    },

    onHide() {
        this.visible = false;
        this.busy = false;
        this.devicesChecking = false;
        this.clearSeekTimer();
        this.clearLocalVolumeTimer();
        this.draggingSeek = false;
        this.stopProgressTimer();
        try {
            companion.onHide();
        } catch (e) {
            // Ignore cleanup errors while leaving the page.
        }
    },

    onDestroy() {
        this.alive = false;
        this.visible = false;
        this.devicesChecking = false;
        this.clearSeekTimer();
        this.clearLocalVolumeTimer();
        this.draggingSeek = false;
        this.stopProgressTimer();
        try {
            companion.onHide();
            companion.end();
        } catch (e) {
            // Ignore cleanup errors while destroying the page.
        }
        this.view = null;
    },

    setError(where, e) {
        this.stopProgressTimer();
        this.clearPoll();
        this.showPlayer = false;
        this.showState = true;
        this.stateTitle = 'Error';
        this.stateHint = 'Tap Refresh to try again';
        this.err = where + ': ' + textOf(e);
        this.updateResumeButton();
    },

    updateLink(linked) {
        this.linkText = linked ? 'HuaSideload' : 'Offline';
        this.linkColor = linked ? '#1db954' : '#ff8a8a';
    },

    updateResumeButton() {
        this.showResume = !!selection.deviceId;
        this.stateButtonsWidth = this.showResume ? 356 : 234;
        this.showSelected = this.showResume;
        this.stateSelected = this.showResume
            ? ('Selected: ' + viewLib.truncateText(selection.deviceName || 'device', 24))
            : '';
    },

    deviceArgs(args) {
        var out = args || {};
        if (selection.deviceId) {
            out.d = selection.deviceId;
        }
        return out;
    },

    deviceLineText(activeName) {
        if (selection.deviceName) {
            return 'Selected: ' + viewLib.truncateText(selection.deviceName, 24);
        }
        return viewLib.truncateText(activeName || 'Spotify', 34);
    },

    onLinkStatus(linked) {
        this.updateLink(linked);
        if (!linked) {
            if (!this.view || this.view.mode === 'loading') {
                this.awaitingLink = true;
            }
            return;
        }
        if (this.awaitingLink && this.visible) {
            this.awaitingLink = false;
            this.enter();
        }
    },

    showLoading() {
        this.stopProgressTimer();
        this.clearPoll();
        this.showPlayer = false;
        this.showState = true;
        this.stateTitle = 'Loading';
        this.stateHint = 'Contacting HuaSideload';
        this.err = '';
        this.updateResumeButton();
    },

    enter() {
        if (!this.companionReady || !this.visible) {
            return;
        }
        var that = this;
        this.read('enter', 6000, { priority: 1 }, function (result) {
            if (!that.alive || !that.visible) {
                return;
            }
            if (result && result.ok === 1 && result.d) {
                that.applySnapshot(result.d, 'enter');
            } else if (result && result.e === 'canceled') {
                // Superseded by a command or navigation.
            } else {
                that.applyError((result && result.e) || 'api', 'enter');
            }
        });
    },

    read(op, budget, options, done) {
        if (!this.companionReady) {
            return;
        }
        try {
            companion.request('sp', op, {}, done, options || { budget: budget });
        } catch (e) {
            this.setError('read', e);
        }
    },

    doRefresh() {
        if (!this.companionReady || this.busy || !this.visible) {
            return;
        }
        var that = this;
        this.err = '';
        if (this.view && this.view.mode === 'ready') {
            this.hintText = 'Refreshing...';
        } else {
            this.showState = true;
            this.showPlayer = false;
            this.stateTitle = 'Connecting';
            this.stateHint = 'Contacting HuaSideload';
            this.updateResumeButton();
        }
        this.read('state', 6000, { priority: 1 }, function (result) {
            if (!that.alive || !that.visible) {
                return;
            }
            if (result && result.ok === 1 && result.d) {
                that.applySnapshot(result.d, 'state');
            } else if (result && result.e === 'canceled') {
                // Ignore superseded reads.
            } else {
                that.applyError((result && result.e) || 'api', 'state');
            }
        });
    },

    applySnapshot(data, op) {
        var previousMode = this.view ? this.view.mode : null;
        var view = viewLib.snapshotView(data, Date.now());
        this.view = view;
        this.updateLink(companion.status().linked);
        if (view.mode === 'ready') {
            this.showPlayer = true;
            this.showState = false;
            this.title = viewLib.truncateText(view.title, 34);
            this.artist = viewLib.truncateText(view.artist, 34);
            this.deviceLine = this.deviceLineText(view.device);
            this.statusText = view.statusText;
            this.statusColor = view.stale ? '#ffb347' : '#1db954';
            this.durationMs = view.durationMs || 0;
            if (!this.draggingSeek) {
                this.seekDisabled = view.seekDisabled || this.busy;
                this.elapsedText = view.elapsedText;
                this.seekValue = viewLib.progressPercent(view, view.progressAnchor);
                this.progressWidth = view.progressWidth;
            }
            this.durationText = view.durationText;
            this.playLabel = view.playLabel;
            this.playBg = view.playDisabled ? '#2a2a2a' : '#1db954';
            this.playFg = view.playDisabled ? '#7a7a7a' : '#0b0b0b';
            this.prevColor = view.prevDisabled ? '#555555' : '#ffffff';
            this.nextColor = view.nextDisabled ? '#555555' : '#ffffff';
            this.likeLabel = view.likeLabel;
            this.likeColor = '#ffffff';
            this.hintText = this.busy ? '' : view.hintText;
            this.err = '';
            this.awaitingLink = false;
            this.devicesChecking = false;
            this.updateResumeButton();
            this.restartProgressTimer();
            this.schedulePoll(view.nx);
        } else {
            this.stopProgressTimer();
            this.clearPoll();
            this.showPlayer = false;
            this.showState = true;
            this.stateTitle = view.stateTitle || 'Nothing playing';
            this.stateHint = view.stateHint || '';
            this.err = '';
            this.awaitingLink = (view.mode === 'offline');
            this.updateResumeButton();
            if (view.mode === 'nodevice') {
                if (selection.deviceId) {
                    this.stateTitle = 'No active playback';
                    this.stateHint = 'Next: tap Resume';
                }
                if (op === 'enter' || op === 'state' || previousMode === 'ready') {
                    this.checkIdleDevices();
                }
            }
        }
    },

    applyError(code, op) {
        var previousMode = this.view ? this.view.mode : null;
        var view = viewLib.errorView(code);
        this.view = view;
        this.stopProgressTimer();
        this.clearPoll();
        this.showPlayer = false;
        this.showState = true;
        this.stateTitle = view.stateTitle;
        this.stateHint = view.stateHint;
        this.err = '';
        this.busy = false;
        this.devicesChecking = false;
        this.awaitingLink = (view.mode === 'offline');
        this.updateResumeButton();
        this.updateLink(companion.status().linked);
        if (view.mode === 'nodevice') {
            if (selection.deviceId) {
                this.stateTitle = 'No active playback';
                this.stateHint = 'Next: tap Resume';
            }
            if (op === 'enter' || op === 'state' || previousMode === 'ready') {
                this.checkIdleDevices();
            }
        }
    },

    // Called once on entry/manual refresh when Spotify reports no active playback.
    checkIdleDevices() {
        if (this.devicesChecking || !this.visible || !this.companionReady) {
            return;
        }
        this.devicesChecking = true;
        var that = this;
        this.read('devices', 6000, { priority: 1 }, function (result) {
            that.devicesChecking = false;
            if (!that.alive || !that.visible || !that.view || that.view.mode !== 'nodevice') {
                return;
            }
            if (result && result.ok === 1 && result.d) {
                var list = viewLib.controllableDevices(result.d);
                if (selection.deviceId) {
                    var found = false;
                    for (var i = 0; i < list.length; i++) {
                        if (String(list[i].i || '') === String(selection.deviceId)) {
                            found = true;
                            break;
                        }
                    }
                    if (!found) {
                        that.stateTitle = 'Selected device unavailable';
                        that.stateHint = 'Tap Refresh or choose a device';
                        that.updateResumeButton();
                        return;
                    }
                }
                var state = viewLib.idleDeviceState(list.length > 0, !!selection.deviceId);
                that.stateTitle = state.title;
                that.stateHint = state.hint;
                that.updateResumeButton();
            } else if (result && (result.e === 'timeout' || result.e === 'send' ||
                                  result.e === 'net' || result.e === 'nosession')) {
                that.applyError('timeout', 'devices');
            }
        });
    },

    clearPoll() {
        try {
            companion.pollAfter(0, function () {});
        } catch (e) {
            // Ignore poll cleanup errors.
        }
    },

    schedulePoll(nx) {
        this.clearPoll();
        if (!this.view || this.view.mode !== 'ready') {
            return;
        }
        var delay = Number(nx) || 0;
        if (delay <= 0 || !this.visible) {
            return;
        }
        var that = this;
        companion.pollAfter(delay, function () {
            if (!that.alive || !that.visible || that.busy) {
                return;
            }
            that.read('poll', 6000, { priority: 0 }, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                if (result && result.ok === 1 && result.d) {
                    that.applySnapshot(result.d, 'poll');
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded poll reads.
                } else {
                    that.applyError((result && result.e) || 'api', 'poll');
                }
            });
        });
    },

    restartProgressTimer() {
        this.stopProgressTimer();
        if (!this.alive || !this.visible || !this.view) {
            return;
        }
        if (this.view.mode !== 'ready' || !this.view.playing) {
            return;
        }
        var that = this;
        this.progressTimer = setInterval(function () {
            if (!that.alive || !that.visible || !that.view) {
                return;
            }
            if (that.view.mode !== 'ready' || !that.view.playing) {
                that.stopProgressTimer();
                return;
            }
            if (that.draggingSeek) {
                return;
            }
            var interp = viewLib.interpolate(that.view, Date.now());
            that.elapsedText = interp.elapsedText;
            that.durationText = interp.durationText;
            that.progressWidth = interp.progressWidth;
            that.seekValue = viewLib.progressPercent(that.view, interp.elapsedMs);
        }, 1000);
    },

    stopProgressTimer() {
        if (this.progressTimer) {
            clearInterval(this.progressTimer);
            this.progressTimer = null;
        }
    },

    sendCommand(op, args) {
        if (!this.companionReady) {
            return;
        }
        var that = this;
        try {
            companion.command('sp', op, args || {}, function (result) {
                if (!that.alive) {
                    return;
                }
                if (!that.visible) {
                    that.busy = false;
                    return;
                }
                that.onCommandResult(result, op);
            }, { budget: 8000 });
        } catch (e) {
            this.busy = false;
            this.setError('command', e);
        }
    },

    onCommandResult(result, op) {
        if (op === 'seek') {
            this.onSeekResult(result);
            return;
        }
        if (!result) {
            this.busy = false;
            return;
        }
        if (result.e === 'canceled') {
            this.busy = false;
            if (this.view && this.view.mode === 'ready') {
                this.hintText = this.view.hintText;
            }
            return;
        }
        if (result.ok === 1 && result.d) {
            this.busy = false;
            this.applySnapshot(result.d, 'command');
            return;
        }
        var code = result.e || 'api';
        this.busy = false;
        if (code === 'nodevice' && op === 'play') {
            this.openDevicesForPending('play', {});
            return;
        }
        if (code === 'auth' || code === 'reauth' || code === 'denied' || code === 'unverified' ||
            code === 'disabled' || code === 'nosvc' || code === 'noop' || code === 'premium' ||
            code === 'nodevice' || code === 'quota') {
            this.applyError(code, 'command');
            return;
        }
        if (code === 'timeout' || code === 'send' || code === 'net') {
            this.applyError('timeout', 'command');
            return;
        }
        if (code === 'busy' || code === 'bad') {
            this.err = viewLib.shortError(code);
            this.hintText = viewLib.shortError(code);
            return;
        }
        this.err = viewLib.shortError(code);
        this.hintText = viewLib.shortError(code);
        this.busy = true;
        var that = this;
        this.read('state', 6000, { priority: 1 }, function (refreshResult) {
            if (!that.alive || !that.visible) {
                that.busy = false;
                return;
            }
            that.busy = false;
            if (refreshResult && refreshResult.ok === 1 && refreshResult.d) {
                that.applySnapshot(refreshResult.d, 'state');
            } else if (refreshResult && refreshResult.e === 'canceled') {
                // Ignore superseded refresh.
            } else {
                that.applyError((refreshResult && refreshResult.e) || 'api', 'state');
            }
        });
    },

    doPlayPause() {
        if (this.busy || !this.view || this.view.mode !== 'ready' || this.view.playDisabled) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand(this.view.playing ? 'pause' : 'play', this.deviceArgs({}));
    },

    doNext() {
        if (this.busy || !this.view || this.view.mode !== 'ready' || this.view.nextDisabled) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand('next', this.deviceArgs({}));
    },

    doPrev() {
        if (this.busy || !this.view || this.view.mode !== 'ready' || this.view.prevDisabled) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand('prev', this.deviceArgs({}));
    },

    clearSeekTimer() {
        if (this.seekTimer) {
            clearTimeout(this.seekTimer);
            this.seekTimer = null;
        }
    },

    clearLocalVolumeTimer() {
        if (this.localVolumeTimer) {
            clearTimeout(this.localVolumeTimer);
            this.localVolumeTimer = null;
        }
    },

    onSwipe(event) {
        if (event && event.direction === 'right') {
            this.clearSeekTimer();
            this.clearLocalVolumeTimer();
            this.stopProgressTimer();
            try {
                app.terminate();
            } catch (e) {
                // Ignore termination failures.
            }
        }
    },

    focusLocalVolume() {
        var slider = this.$refs && this.$refs.localVolumeSlider;
        var seek = this.$refs && this.$refs.seekSlider;
        if (seek && typeof seek.rotation === 'function') {
            try { seek.rotation({ focus: false }); } catch (e) {}
        }
        if (!slider) {
            return;
        }
        try {
            if (typeof slider.rotation === 'function') {
                slider.rotation({ focus: true });
            } else if (typeof slider.focus === 'function') {
                slider.focus({ focus: true });
            }
        } catch (e) {
            // Crown focus is best-effort.
        }
    },

    focusSeek() {
        var slider = this.$refs && this.$refs.seekSlider;
        var local = this.$refs && this.$refs.localVolumeSlider;
        if (local && typeof local.rotation === 'function') {
            try { local.rotation({ focus: false }); } catch (e) {}
        }
        if (!slider) {
            return;
        }
        try {
            if (typeof slider.rotation === 'function') {
                slider.rotation({ focus: true });
            } else if (typeof slider.focus === 'function') {
                slider.focus({ focus: true });
            }
        } catch (e) {
            // Crown focus is best-effort.
        }
    },

    readLocalVolume() {
        if (!this.companionReady || !this.visible) {
            this.localShown = false;
            return;
        }
        var that = this;
        try {
            companion.request('mv', 'state', {}, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                if (result && result.ok === 1 && result.d && Number(result.d.xp || 0) === 1) {
                    var level = Math.max(0, Math.min(100, Math.round(Number(result.d.vo) || 0)));
                    that.localShown = true;
                    that.localVolume = level;
                    that.localVolumeText = level + '%';
                    that.localVolumeConfirmed = level;
                    setTimeout(function () {
                        if (that.alive && that.visible) { that.focusLocalVolume(); }
                    }, 60);
                } else {
                    that.localShown = false;
                }
            }, { budget: 4000, priority: 1 });
        } catch (e) {
            this.localShown = false;
        }
    },

    onLocalVolumeChange(event) {
        var next = sliderNumber(event);
        if (next === null || isNaN(next) || !this.localShown) {
            return;
        }
        var target = Math.max(0, Math.min(100, Math.round(next)));
        this.localVolume = target;
        this.localVolumeText = target + '%';
        this.clearLocalVolumeTimer();
        var that = this;
        this.localVolumeTimer = setTimeout(function () {
            that.localVolumeTimer = null;
            that.commitLocalVolume();
        }, 300);
    },

    commitLocalVolume() {
        if (!this.localShown || !this.visible || !this.companionReady) {
            return;
        }
        if (this.localVolumeBusy) {
            var that = this;
            this.localVolumeTimer = setTimeout(function () {
                that.localVolumeTimer = null;
                that.commitLocalVolume();
            }, 200);
            return;
        }
        var target = Math.max(0, Math.min(100, Math.round(Number(this.localVolume) || 0)));
        if (target === this.localVolumeConfirmed) {
            this.localVolumeText = target + '%';
            return;
        }
        this.localVolumeBusy = true;
        var current = this;
        try {
            companion.command('mv', 'set', { v: target }, function (result) {
                if (!current.alive || !current.visible) {
                    current.localVolumeBusy = false;
                    return;
                }
                current.localVolumeBusy = false;
                if (result && result.ok === 1 && result.d) {
                    var actual = Math.max(0, Math.min(100, Math.round(Number(result.d.af) || target)));
                    current.localVolume = actual;
                    current.localVolumeText = actual + '%';
                    current.localVolumeConfirmed = actual;
                    if (actual !== target) {
                        current.hintText = 'iPhone volume ' + actual + '%';
                    }
                    setTimeout(function () {
                        if (current.alive && current.visible) { current.focusLocalVolume(); }
                    }, 40);
                    return;
                }
                current.localVolume = current.localVolumeConfirmed;
                current.localVolumeText = current.localVolumeConfirmed + '%';
                var code = (result && result.e) || 'api';
                current.err = (code === 'volfail') ? 'iPhone volume failed' : viewLib.shortError(code);
            }, { budget: 8000 });
        } catch (e) {
            this.localVolumeBusy = false;
            this.localVolume = this.localVolumeConfirmed;
            this.localVolumeText = this.localVolumeConfirmed + '%';
            this.err = 'Could not send volume';
        }
    },

    onSeekChange(event) {
        var target = sliderNumber(event);
        if (target === null || isNaN(target) || this.busy ||
            !this.view || this.view.mode !== 'ready') {
            return;
        }
        if (!this.draggingSeek && this.seekDisabled) {
            return;
        }
        if (this.view.seekDisabled) {
            this.err = 'Seeking is not allowed';
            this.hintText = 'Seeking is not allowed';
            return;
        }
        this.draggingSeek = true;
        this.err = '';
        this.seekValue = Math.max(0, Math.min(100, Math.round(target)));
        this.seekTargetMs = viewLib.seekTargetMs(this.view, this.seekValue);
        var preview = viewLib.seekPreview(this.view, this.seekTargetMs);
        this.elapsedText = preview.elapsedText;
        this.durationText = preview.durationText;
        this.progressWidth = preview.progressWidth;
        var that = this;
        this.clearSeekTimer();
        this.seekTimer = setTimeout(function () {
            that.seekTimer = null;
            that.commitSeek();
        }, 320);
    },

    commitSeek() {
        if (!this.draggingSeek || this.busy || !this.view || this.view.mode !== 'ready') {
            return;
        }
        if (this.view.seekDisabled) {
            this.draggingSeek = false;
            this.restoreSeekPosition();
            this.err = 'Seeking is not allowed';
            return;
        }
        this.busy = true;
        this.seekInFlight = true;
        this.hintText = 'Seeking...';
        this.sendCommand('seek', this.deviceArgs({ p: this.seekTargetMs }));
    },

    onSeekResult(result) {
        this.busy = false;
        this.seekInFlight = false;
        this.draggingSeek = false;
        if (!result) {
            this.restoreSeekPosition();
            this.err = 'Seek failed';
            return;
        }
        if (result.ok === 1 && result.d) {
            this.applySnapshot(result.d, 'command');
            return;
        }
        if (result.e === 'canceled') {
            this.restoreSeekPosition();
            return;
        }
        this.restoreSeekPosition();
        var code = result.e || 'api';
        this.err = (code === 'timeout' || code === 'send' || code === 'net')
            ? 'Disconnected'
            : (code === 'nodevice' ? 'Playback unavailable' : viewLib.shortError(code));
        this.hintText = this.err;
    },

    restoreSeekPosition() {
        if (!this.view || this.view.mode !== 'ready') {
            return;
        }
        var actual = viewLib.interpolate(this.view, Date.now());
        this.elapsedText = actual.elapsedText;
        this.durationText = actual.durationText;
        this.progressWidth = actual.progressWidth;
        this.seekValue = viewLib.progressPercent(this.view, actual.elapsedMs);
        this.seekTargetMs = actual.elapsedMs;
        this.seekDisabled = this.view.seekDisabled;
    },

    doLike() {
        if (this.busy || !this.view || this.view.mode !== 'ready') {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand('like', { on: this.view.likeOn });
    },

    doResume() {
        if (this.busy || !this.companionReady || !this.visible || !selection.deviceId) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.stateHint = 'Sending...';
        this.sendCommand('play', { d: selection.deviceId });
    },

    openLibrary() {
        if (!this.companionReady) {
            return;
        }
        this.stopProgressTimer();
        try {
            router.replace({ uri: 'pages/library/library' });
        } catch (e) {
            this.setError('nav', e);
        }
    },

    openDevices() {
        if (!this.companionReady) {
            return;
        }
        this.openDevicesForPending('', null);
    },

    openVolume() {
        if (!this.companionReady) {
            return;
        }
        // Always open: the volume page explains a latched/unsupported Spotify device and
        // exposes the separate opt-in iPhone media-volume probe when it is enabled.
        this.clearSeekTimer();
        this.clearLocalVolumeTimer();
        this.stopProgressTimer();
        try {
            router.replace({ uri: 'pages/volume/volume' });
        } catch (e) {
            this.setError('nav', e);
        }
    },

    openDevicesForPending(op, args) {
        if (!this.companionReady) {
            return;
        }
        this.stopProgressTimer();
        var that = this;
        selection.navigate(router, 'pages/devices/devices', {
            pendingOp: op,
            pendingArgs: args || null,
            returnUri: 'pages/player/player'
        }, function (error) {
            that.stateHint = error;
            that.hintText = error;
        });
    }
};
