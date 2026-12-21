import router from '@system.router';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

var PAGE = 4;

export default {
    data: {
        playlistName: 'Playlist',
        err: '',
        showList: false,
        showState: true,
        stateTitle: 'Loading',
        stateHint: 'Loading tracks',
        n0: '', n1: '', n2: '', n3: '',
        a0: '', a1: '', a2: '', a3: '',
        show0: false, show1: false, show2: false, show3: false,
        playBg: '#1db954',
        playFg: '#0b0b0b',
        playLabel: 'Play playlist',
        prevColor: '#555555',
        nextColor: '#555555',
        pageLabel: 'Page 1'
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.loading = false;
        this.busy = false;
        this.off = 0;
        this.hasMore = false;
        this.rows = [];
        this.awaitingLink = false;
        var that = this;
        try {
            companion.openSession();
            companion.onStatus(function (linked) {
                if (!that.alive) {
                    return;
                }
                if (linked && that.awaitingLink && that.visible && !that.busy && !that.loading) {
                    that.awaitingLink = false;
                    that.load(that.off);
                }
            });
            companion.start(function () {});
            this.companionReady = true;
        } catch (e) {
            this.showErrorPanel('Error', 'Could not start companion');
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
            that.playlistName = viewLib.truncateText(selection.name || 'Playlist', 24);
            if (!that.companionReady) {
                that.showErrorPanel('Error', 'Could not start companion');
                return;
            }
            try {
                companion.onShow();
            } catch (e) {
                // Ignore lifecycle errors.
            }
            if (!selection.id) {
                that.showErrorPanel('Playlist unavailable', 'Choose a playlist again');
                return;
            }
            that.load(selection.getPosition('playlist', 0));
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
        this.rows = [];
        try {
            companion.onHide();
            companion.end();
        } catch (e) {
            // Ignore cleanup errors.
        }
    },

    showErrorPanel(title, hint) {
        this.showList = false;
        this.showState = true;
        this.stateTitle = title;
        this.stateHint = hint;
        this.prevColor = '#555555';
        this.nextColor = '#555555';
    },

    setBusy(value) {
        this.busy = !!value;
        if (this.busy) {
            this.playBg = '#2a2a2a';
            this.playFg = '#7a7a7a';
            this.playLabel = 'Sending...';
        } else {
            this.playBg = '#1db954';
            this.playFg = '#0b0b0b';
            this.playLabel = 'Play playlist';
        }
    },

    load(offset) {
        if (!this.companionReady || !this.visible || !selection.id || this.loading) {
            return;
        }
        if (offset < 0) {
            offset = 0;
        }
        this.loading = true;
        this.err = '';
        this.showList = false;
        this.showState = true;
        this.stateTitle = 'Loading';
        this.stateHint = 'Loading tracks';
        var that = this;
        try {
            companion.request('sp', 'pli', { id: selection.id, off: offset }, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                that.loading = false;
                if (result && result.ok === 1 && result.d) {
                    that.applyPage(result.d, offset);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded reads.
                } else {
                    var code = (result && result.e) || 'api';
                    if (code === 'api') {
                        that.showErrorPanel('Playlist unavailable', 'Try Play playlist or another list');
                    } else {
                        var state = viewLib.errorView(code);
                        that.showErrorPanel(state.stateTitle, state.stateHint);
                        that.awaitingLink = (state.mode === 'offline');
                    }
                    that.err = (code === 'timeout' || code === 'send' || code === 'net') ? 'Phone timeout' : viewLib.shortError(code);
                }
            }, { budget: 6000, priority: 1 });
        } catch (e) {
            this.loading = false;
            this.showErrorPanel('Error', 'Tap Refresh');
        }
    },

    applyPage(data, requestedOffset) {
        var items = viewLib.pageItems(data);
        this.rows = items;
        this.off = Math.max(0, Number(data.off) || requestedOffset || 0);
        this.hasMore = viewLib.pageHasMore(data);
        this.n0 = items.length > 0 ? viewLib.truncateText(items[0].n || 'Unavailable', 30) : '';
        this.n1 = items.length > 1 ? viewLib.truncateText(items[1].n || 'Unavailable', 30) : '';
        this.n2 = items.length > 2 ? viewLib.truncateText(items[2].n || 'Unavailable', 30) : '';
        this.n3 = items.length > 3 ? viewLib.truncateText(items[3].n || 'Unavailable', 30) : '';
        this.a0 = items.length > 0 ? viewLib.truncateText(items[0].a || '', 34) : '';
        this.a1 = items.length > 1 ? viewLib.truncateText(items[1].a || '', 34) : '';
        this.a2 = items.length > 2 ? viewLib.truncateText(items[2].a || '', 34) : '';
        this.a3 = items.length > 3 ? viewLib.truncateText(items[3].a || '', 34) : '';
        this.show0 = items.length > 0;
        this.show1 = items.length > 1;
        this.show2 = items.length > 2;
        this.show3 = items.length > 3;
        this.prevColor = this.off >= PAGE ? '#ffffff' : '#555555';
        this.nextColor = this.hasMore ? '#ffffff' : '#555555';
        this.pageLabel = 'Page ' + (Math.floor(this.off / PAGE) + 1);
        selection.setPosition('playlist', this.off);
        if (items.length === 0) {
            this.showErrorPanel('No tracks', 'Try another playlist');
        } else {
            this.showList = true;
            this.showState = false;
            this.awaitingLink = false;
        }
    },

    playAt(index) {
        if (this.busy || !this.companionReady || !this.visible || !selection.id) {
            return;
        }
        var position = index < 0 ? 0 : this.off + index;
        var baseArgs = { u: 'spotify:playlist:' + selection.id, off: position };
        var args = { u: baseArgs.u, off: baseArgs.off };
        if (selection.deviceId) {
            args.d = selection.deviceId;
        }
        this.err = '';
        this.setBusy(true);
        var that = this;
        try {
            companion.command('sp', 'playpl', args, function (result) {
                if (!that.alive) {
                    return;
                }
                that.setBusy(false);
                if (!that.visible) {
                    return;
                }
                if (result && result.ok === 1) {
                    try {
                        router.replace({ uri: 'pages/player/player' });
                    } catch (e) {
                        that.err = 'Navigation error';
                    }
                    return;
                }
                if (result && result.e === 'canceled') {
                    return;
                }
                var code = (result && result.e) || 'api';
                if (code === 'nodevice') {
                    selection.navigate(router, 'pages/devices/devices', {
                        pendingOp: 'playpl',
                        pendingArgs: baseArgs,
                        returnUri: 'pages/playlist/playlist'
                    }, function (error) {
                        that.err = error;
                    });
                    return;
                }
                // Keep browsing available while idle or when a player command fails.
                that.err = (code === 'timeout' || code === 'send' || code === 'net') ? 'Phone timeout' : viewLib.shortError(code);
                that.awaitingLink = (code === 'timeout' || code === 'send' || code === 'net');
            }, { budget: 8000 });
        } catch (e) {
            this.setBusy(false);
            this.err = 'Playback error';
        }
    },

    playAll() { this.playAt(0); },
    open0() { this.playAt(0); },
    open1() { this.playAt(1); },
    open2() { this.playAt(2); },
    open3() { this.playAt(3); },

    doRefresh() {
        if (!this.loading && !this.busy) {
            this.load(this.off);
        }
    },

    doPrev() {
        if (!this.loading && !this.busy && this.off >= PAGE) {
            this.load(this.off - PAGE);
        }
    },

    doNext() {
        if (!this.loading && !this.busy && this.hasMore) {
            this.load(this.off + PAGE);
        }
    },

    onSwipe(event) {
        if (event && event.direction === 'right') {
            this.goLists();
        }
    },

    goLists() {
        var that = this;
        selection.navigate(router, 'pages/playlists/playlists', {}, function (error) {
            that.err = error;
        });
    }
};
