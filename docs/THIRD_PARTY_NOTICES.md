# Third-party notices

> **This project as a whole** is a modified version of HuaSideload by Burak Arslan (AGPL-3.0).
> See [`../NOTICE.md`](../NOTICE.md) for that attribution and the modification notice; the entries
> below cover libraries and sources used *inside* it.

## flutter_volume_controller (direct MPVolumeView slider.value assignment)

The replacement iPhone media-volume write in
`HuaSideload/Services/MediaVolume/SystemMediaVolume.swift` reviewed and uses
only the main-queue direct slider assignment pattern from this project:

- Repository: https://github.com/yosemiteyss/flutter_volume_controller
- Reviewed revision: `def69b5f049aa9018b9c875200a1ffae7e99fe62` (main)
- License: MIT
- Files reviewed: `ios/flutter_volume_controller/Sources/flutter_volume_controller/Extensions.swift`,
  `ios/flutter_volume_controller/Sources/flutter_volume_controller/VolumeController.swift`

The plugin's Flutter method channel, system UI, listener, and exact audio-session
helpers were not copied as a library. HuaSideload implements the reviewed detached
one-view `MPVolumeView` pattern and next-main-queue-turn direct slider assignment,
with its session-activation variable through its own bounded `mv` lease:
`.playback` + `.mixWithOthers` before activation, no ducking, route override, silent
loop, or synthetic touch; it holds the lease through bounded verification, restores
the prior configuration and releases only the session that probe acquired. It reads
`AVAudioSession.outputVolume` and assigns the slider once per explicit tap.

### MIT License

Copyright (c) 2022 yosemiteyss

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## cordova-plugin-boogie-volumebuttons (iOS volume set/readback)

The iPhone media-volume probe in
`HuaSideload/Services/MediaVolume/SystemMediaVolume.swift` ports only the iOS
`MPVolumeView` set/readback technique from this project:

- Repository: https://github.com/boogie/cordova-plugin-boogie-volumebuttons
- Pinned revision: `8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c` (v1.1.0)
- License: MIT

The Cordova bridge, ambient/background audio loop, CallKit integration, audio
session category activation, volume-button gesture detection and baseline
snap-back were deliberately not copied. HuaSideload only uses a hidden
`MPVolumeView` slider to set the current route's media volume and reads
`AVAudioSession.outputVolume` back.

### MIT License

Copyright (c) 2026 András Bártházi

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
