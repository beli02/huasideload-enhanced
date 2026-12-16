import router from '@system.router';
import viewLib from '../../common/spotifyView.js';
import selection from '../../common/selection.js';

export default {
    data: {
        footText: ''
    },

    onShow() {
        this.footText = selection.deviceName
            ? ('Device: ' + viewLib.truncateText(selection.deviceName, 26))
            : 'Device: Auto';
    },

    goBack() {
        try {
            router.replace({ uri: 'pages/player/player' });
        } catch (e) {
            // Ignore navigation errors.
        }
    },

    openLiked() {
        try {
            router.replace({ uri: 'pages/liked/liked' });
        } catch (e) {
            // Ignore navigation errors.
        }
    },

    openAlbums() {
        try {
            router.replace({ uri: 'pages/albums/albums' });
        } catch (e) {
            // Ignore navigation errors.
        }
    },

    openPlaylists() {
        try {
            router.replace({ uri: 'pages/playlists/playlists' });
        } catch (e) {
            // Ignore navigation errors.
        }
    },

    openDevices() {
        selection.returnUri = 'pages/library/library';
        try {
            router.replace({ uri: 'pages/devices/devices' });
        } catch (e) {
            // Ignore navigation errors.
        }
    }
};
