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
        stateHint: 'Loading playlists',
        n0: '', n1: '', n2: '', n3: '', n4: '', n5: '', n6: '', n7: '',
        show0: false, show1: false, show2: false, show3: false,
        show4: false, show5: false, show6: false, show7: false,
        prevColor: '#555555',
        nextColor: '#555555',
        pageLabel: 'Page 1'
    },

    onInit() {
        this.alive = true;
        this.visible = false;
        this.companionReady = false;
        this.loading = false;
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
                if (linked && that.awaitingLink && that.visible) {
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
        var that = this;
        selection.load(function () {
            if (!that.alive || !that.visible) {
                return;
            }
            if (!that.companionReady) {
                that.showErrorPanel('Error', 'Could not start companion');
                return;
            }
            try {
                companion.onShow();
                that.load(0);
            } catch (e) {
                that.showErrorPanel('Error', 'Could not load playlists');
            }
        });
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

    load(offset) {
        if (!this.companionReady || !this.visible) {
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
        this.stateHint = 'Loading playlists';
        var that = this;
        try {
            companion.request('sp', 'pls', { off: offset }, function (result) {
                if (!that.alive || !that.visible) {
                    return;
                }
                that.loading = false;
                if (result && result.ok === 1 && result.d) {
                    that.applyPage(result.d, offset);
                } else if (result && result.e === 'canceled') {
                    // Ignore superseded list reads.
                } else {
                    var code = (result && result.e) || 'api';
                    var state = viewLib.errorView(code);
                    that.showErrorPanel(state.stateTitle, state.stateHint);
                    that.err = viewLib.shortError(code);
                    that.awaitingLink = (state.mode === 'offline');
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
        var labels = [];
        for (var i = 0; i < items.length; i++) {
            labels.push(viewLib.truncateText(items[i].n || 'Playlist', 30));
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
            this.showErrorPanel('No playlists', 'Create a playlist in Spotify');
        } else {
            this.showList = true;
            this.showState = false;
            this.awaitingLink = false;
        }
    },

    openAt(index) {
        if (!this.rows || index < 0 || index >= this.rows.length) {
            return;
        }
        var row = this.rows[index];
        selection.save({
            id: String(row.i || ''),
            name: String(row.n || 'Playlist'),
            off: 0,
            pendingOp: '',
            pendingArgs: null,
            returnUri: ''
        });
        try {
            router.replace({ uri: 'pages/playlist/playlist' });
        } catch (e) {
            this.err = 'Navigation error';
            this.showErrorPanel('Error', 'Tap Refresh');
        }
    },

    open0() { this.openAt(0); },
    open1() { this.openAt(1); },
    open2() { this.openAt(2); },
    open3() { this.openAt(3); },
    open4() { this.openAt(4); },
    open5() { this.openAt(5); },
    open6() { this.openAt(6); },
    open7() { this.openAt(7); },

    doRetry() {
        if (!this.loading) {
            this.load(this.off);
        }
    },

    doPrev() {
        if (!this.loading && this.off >= 8) {
            this.load(this.off - 8);
        }
    },

    doNext() {
        if (!this.loading && this.hasMore) {
            this.load(this.off + 8);
        }
    },

    goBack() {
        try {
            router.replace({ uri: 'pages/library/library' });
        } catch (e) {
            this.showErrorPanel('Error', 'Could not open Library');
        }
    }
};
