import router from '@system.router';
import companion from '../../common/companion.js';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

export default {
    data: {
        playlistName: 'Playlist',
        err: '',
        showList: false,
        showState: true,
        stateTitle: 'Loading',
        stateHint: 'Loading tracks',
        n0: '', n1: '', n2: '', n3: '', n4: '', n5: '', n6: '', n7: '',
        show0: false, show1: false, show2: false, show3: false,
        show4: false, show5: false, show6: false, show7: false,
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
                if (linked && that.awaitingLink && that.visible && !that.busy) {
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
        this.err = '';
        this.playlistName = viewLib.truncateText(selection.name || 'Playlist', 24);
        if (!this.companionReady) {
            this.showErrorPanel('Error', 'Could not start companion');
            return;
        }
        try {
            companion.onShow();
        } catch (e) {
            // Ignore lifecycle errors.
        }
        if (!selection.id) {
            this.showErrorPanel('Playlist unavailable', 'Choose a playlist again');
            return;
        }
        this.load(0);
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
        if (!this.companionReady || !this.visible || !selection.id) {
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
                        // Editorial/restricted playlists may return 404 for items; playback is separate.
                        that.showErrorPanel('Playlist unavailable', 'Try Play playlist or another list');
                    } else {
                        var state = viewLib.errorView(code);
                        that.showErrorPanel(state.stateTitle, state.stateHint);
                        that.awaitingLink = (state.mode === 'offline');
                    }
                    that.err = viewLib.shortError(code);
                }
            }, { budget: 6000, priority: 1 });
        } catch (e) {
            this.loading = false;
            this.showErrorPanel('Error', 'Tap Retry');
        }
    },

    applyPage(data, requestedOffset) {
        var items = viewLib.pageItems(data);
        this.rows = items;
        this.off = Math.max(0, Number(data.off) || requestedOffset || 0);
        this.hasMore = viewLib.pageHasMore(data);
        var labels = [];
        for (var i = 0; i < items.length; i++) {
            labels.push(viewLib.trackLabel(items[i].n, items[i].a));
        }
        this.n0 = labels.length > 0 ? labels[0] : '';
        this.n1 = labels.length > 1 ? labels[1] : '';
        this.n2 = labels.length > 2 ? labels[2] : '';
        this.n3 = labels.length > 3 ? labels[3] : '';
        this.n4 = labels.length > 4 ? labels[4] : '';
        this.n5 = labels.length > 5 ? labels[5] : '';
        this.n6 = labels.length > 6 ? labels[6] : '';
        this.n7 = labels.length > 7 ? labels[7] : '';
        this.show0 = labels.length > 0;
        this.show1 = labels.length > 1;
        this.show2 = labels.length > 2;
        this.show3 = labels.length > 3;
        this.show4 = labels.length > 4;
        this.show5 = labels.length > 5;
        this.show6 = labels.length > 6;
        this.show7 = labels.length > 7;
        this.prevColor = this.off >= 8 ? '#ffffff' : '#555555';
        this.nextColor = this.hasMore ? '#ffffff' : '#555555';
        this.pageLabel = 'Page ' + (Math.floor(this.off / 8) + 1);
        if (labels.length === 0) {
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
        this.err = '';
        this.setBusy(true);
        var that = this;
        try {
            companion.command('sp', 'playpl', { u: 'spotify:playlist:' + selection.id, off: position }, function (result) {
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
                var state = viewLib.errorView(code);
                that.err = viewLib.shortError(code);
                that.awaitingLink = (state.mode === 'offline');
                if (code === 'api' || code === 'rate') {
                    // Playback availability is separate from list browsing: keep the list and show error.
                    return;
                }
                that.showErrorPanel(state.stateTitle, state.stateHint);
            }, { budget: 8000 });
        } catch (e) {
            this.setBusy(false);
            this.showErrorPanel('Error', 'Tap Retry');
        }
    },

    playAll() { this.playAt(0); },
    open0() { this.playAt(0); },
    open1() { this.playAt(1); },
    open2() { this.playAt(2); },
    open3() { this.playAt(3); },
    open4() { this.playAt(4); },
    open5() { this.playAt(5); },
    open6() { this.playAt(6); },
    open7() { this.playAt(7); },

    doRetry() {
        if (!this.loading && !this.busy) {
            this.load(this.off);
        }
    },

    doPrev() {
        if (!this.loading && !this.busy && this.off >= 8) {
            this.load(this.off - 8);
        }
    },

    doNext() {
        if (!this.loading && !this.busy && this.hasMore) {
            this.load(this.off + 8);
        }
    },

    goLists() {
        try {
            router.replace({ uri: 'pages/playlists/playlists' });
        } catch (e) {
            this.err = 'Navigation error';
        }
    }
};
