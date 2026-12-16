import router from '@system.router';

// Splash first: the verified bridge must not start on the very first page at launch.
export default {
    data: {},
    onShow() {
        setTimeout(function () {
            router.replace({ uri: 'pages/player/player' });
        }, 400);
    }
};
