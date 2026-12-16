import router from '@system.router';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';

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
        playLabel: 'Play',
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
        this.view = null;
        this.progressTimer = null;
        var that = this;
        try {
            // openSession first: it clears prior page state/listeners; register status after it.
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
                        that.applyError('timeout');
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
        if (!this.companionReady) {
            this.applyError('timeout');
            return;
        }
        try {
            companion.onShow();
            this.updateLink(companion.status().linked);
            if (!this.view || this.view.mode !== 'ready') {
                this.showLoading();
            }
            this.enter();
            this.restartProgressTimer();
        } catch (e) {
            this.setError('show', e);
        }
    },

    onHide() {
        this.visible = false;
        this.busy = false;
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
        this.stateHint = 'Tap Retry to try again';
        this.err = where + ': ' + textOf(e);
    },

    updateLink(linked) {
        this.linkText = linked ? 'HuaSideload' : 'Offline';
        this.linkColor = linked ? '#1db954' : '#ff8a8a';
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
                that.applySnapshot(result.d);
            } else if (result && result.e === 'canceled') {
                // Superseded by a command or navigation; its callback owns the UI now.
            } else {
                that.applyError((result && result.e) || 'api');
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
        }
        this.read('state', 6000, { priority: 1 }, function (result) {
            if (!that.alive || !that.visible) {
                return;
            }
            if (result && result.ok === 1 && result.d) {
                that.applySnapshot(result.d);
            } else if (result && result.e === 'canceled') {
                // Ignore superseded reads.
            } else {
                that.applyError((result && result.e) || 'api');
            }
        });
    },

    applySnapshot(data) {
        var view = viewLib.snapshotView(data, Date.now());
        this.view = view;
        this.updateLink(companion.status().linked);
        if (view.mode === 'ready') {
            this.showPlayer = true;
            this.showState = false;
            this.title = viewLib.truncateText(view.title, 34);
            this.artist = viewLib.truncateText(view.artist, 28);
            this.deviceLine = viewLib.truncateText(view.device || 'Spotify', 30);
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
        }
    },

    applyError(code) {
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
        this.awaitingLink = (view.mode === 'offline');
        this.updateLink(companion.status().linked);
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
                    that.applySnapshot(result.d);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded poll reads.
                } else {
                    that.applyError((result && result.e) || 'api');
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
            this.applySnapshot(result.d);
            return;
        }
        var code = result.e || 'api';
        this.busy = false;
        if (code === 'auth' || code === 'reauth' || code === 'denied' || code === 'unverified' ||
            code === 'disabled' || code === 'nosvc' || code === 'noop' || code === 'premium' ||
            code === 'nodevice' || code === 'quota') {
            this.applyError(code);
            return;
        }
        if (code === 'timeout' || code === 'send' || code === 'net') {
            this.applyError('timeout');
            return;
        }
        if (code === 'busy' || code === 'bad') {
            this.err = viewLib.shortError(code);
            this.hintText = viewLib.shortError(code);
            return;
        }
        // api/rate: keep the player visible, report the error and resync state before re-enabling.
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
                that.applySnapshot(refreshResult.d);
            } else if (refreshResult && refreshResult.e === 'canceled') {
                // Ignore superseded refresh.
            } else {
                that.applyError((refreshResult && refreshResult.e) || 'api');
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
        this.sendCommand(this.view.playing ? 'pause' : 'play', {});
    },

    doNext() {
        if (this.busy || !this.view || this.view.mode !== 'ready' || this.view.nextDisabled) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand('next', {});
    },

    doPrev() {
        if (this.busy || !this.view || this.view.mode !== 'ready' || this.view.prevDisabled) {
            return;
        }
        this.busy = true;
        this.err = '';
        this.hintText = 'Sending...';
        this.sendCommand('prev', {});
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

    openPlaylists() {
        if (!this.companionReady) {
            return;
        }
        this.stopProgressTimer();
        try {
            router.replace({ uri: 'pages/playlists/playlists' });
        } catch (e) {
            this.setError('nav', e);
        }
    }
};
