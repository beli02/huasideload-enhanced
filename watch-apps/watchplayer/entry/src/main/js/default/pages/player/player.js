import router from '@system.router';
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
        playLabel: 'Resume',
        playBg: '#2a2a2a',
        playFg: '#7a7a7a',
        prevColor: '#555555',
        nextColor: '#555555',
        likeLabel: 'Like',
        likeColor: '#555555',
        hintText: ''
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
            } catch (e) {
                that.setError('show', e);
            }
        });
    },

    onHide() {
        this.visible = false;
        this.busy = false;
        this.devicesChecking = false;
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
            this.elapsedText = view.elapsedText;
            this.durationText = view.durationText;
            this.progressWidth = view.progressWidth;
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
                        selection.save({ deviceId: '', deviceName: '' });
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
            var interp = viewLib.interpolate(that.view, Date.now());
            that.elapsedText = interp.elapsedText;
            that.durationText = interp.durationText;
            that.progressWidth = interp.progressWidth;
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
        selection.save({ returnUri: 'pages/player/player', pendingOp: '', pendingArgs: null });
        this.navigateDevices();
    },

    openDevicesForPending(op, args) {
        if (!this.companionReady) {
            return;
        }
        selection.save({
            pendingOp: op,
            pendingArgs: args || {},
            returnUri: 'pages/player/player'
        });
        this.navigateDevices();
    },

    navigateDevices() {
        this.stopProgressTimer();
        try {
            router.replace({ uri: 'pages/devices/devices' });
        } catch (e) {
            this.setError('nav', e);
        }
    }
};
