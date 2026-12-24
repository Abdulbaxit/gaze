![Gaze: unlock your Mac by looking at it](docs/banner.png)

[![Build](https://github.com/Abdulbaxit/gaze/actions/workflows/build.yml/badge.svg)](https://github.com/Abdulbaxit/gaze/actions/workflows/build.yml)

Unlock your Mac by looking at it. A small menu-bar app for macOS 14+ that uses the built-in
camera, runs entirely on your Mac (nothing leaves it), and works on Intel Macs too.

Lock the Mac, walk away, come back: Gaze sees you, shows a Face ID-style card on the lock screen,
and opens it.

<p align="center">
  <img src="docs/unlock.gif" width="48%" alt="Gaze recognizes you: the card looks for you, spins while checking, turns green with a checkmark and 'Welcome back', then zooms away as the Mac opens">
  <img src="docs/fallback.gif" width="48%" alt="Someone else: the card checks, frowns and shakes 'Not recognized', then rests on 'Use your finger' with a Touch ID icon">
</p>

Left: it's you, so the Mac opens. Right: it isn't, so after a few tries the camera rests and the card
asks for Touch ID instead.

## Set up

1. Build it (see [Build](#build)) and open `build/Gaze.app`. A Face ID icon appears in the menu
   bar; click it to open Settings (right-click for a quick menu).
2. **General:** allow Camera and Accessibility. Accessibility lets Gaze type at the lock screen.
3. **Password:** save your Mac password. It's checked against your account first.
4. **Face:** click Set Up Face, look at the camera, then slowly turn your head a little left and
   right until it's done.
5. Press ⌃⌘Q to lock, look away for 2 seconds, then look back.

## How it works

1. When you come back to a locked Mac (the display wakes, or you touch a key or the trackpad),
   Gaze turns on the built-in camera for up to 10 seconds. It never scans in the first 3 seconds
   after you lock on purpose.
2. Apple's Vision finds your face. Gaze lines it up and turns it into 128 numbers with the SFace model.
3. Two frames in a row must match the face you enrolled. If "Require a blink" is on (it's off by
   default), you must also blink.
4. Gaze then types your saved Mac password into the lock screen and presses Return.

With "Scan by itself" on, Gaze also watches for up to 2 minutes after you lock: once it has seen no
face for 2 seconds, the next face it sees starts a scan (up to 3), waking the display if needed.
Then the camera turns off and the card asks for Touch ID or a key press.

Extras, each with its own switch in Settings:

- **Learns your look.** After Gaze unlocks, it keeps a look of you it hadn't seen before (glasses,
  low light), up to 15. If a scan falls just short and you type your password within 30 seconds,
  that look is kept too, as Face ID does. The average face from setup never changes.
- **Lights your face in the dark.** If the camera sees only darkness, a warm glow comes up around
  the screen's edges and the display goes to full brightness until the scan ends.

  <img src="docs/dark.png" width="440" alt="The lock screen in the dark: a warm white glow around the edges lights your face while the card looks for you">
- **Sound and haptics.** Apple Pay's chime when you're recognized (or one of 15 other sounds, at
  the volume you choose), and trackpad taps: one when it sees a face, two when it recognizes you,
  three when it doesn't.

macOS has no way for an app to add its own unlock method, so typing the password is the only
option. Every face-unlock app for the Mac works this way.

## Safety

- Your password and face template stay in your login keychain. The password is checked against
  your account before it's saved.
- Keys go only to the lock screen's own process (`loginwindow`, checked by its Apple signature),
  never to the system-wide event stream. The screen must still be locked before every key.
- Gaze gives up after 5 scans that saw a face but not yours. It pauses if macOS refuses the saved
  password twice.
- Face unlock is weaker than a password. With the blink off, a clear photo of you could unlock
  the Mac; turning on "Require a blink" stops that, but a video of you or a look-alike might still
  get in. Turn it off from the menu bar whenever that matters.
- The lock-screen card, haptics, screen brightness and Lock Screen Now use private macOS
  frameworks (SkyLight, MultitouchSupport, DisplayServices, login). A macOS update could break
  them; Gaze looks them up at run time, so the unlock itself keeps working without them.

## Build

Needs only the Command Line Tools (no Xcode):

```sh
scripts/build.sh            # build/Gaze.app
open build/Gaze.app
```

The script signs with your Apple Development certificate if you have one. Its team ID keeps
Camera, Accessibility and keychain access across rebuilds. Without one it falls back to ad hoc
signing, and macOS asks for permissions again after every rebuild. Set `GAZE_SIGN_IDENTITY` to
pick a certificate.

`swift test` runs the tests. `scripts/release.sh` builds a universal app (Apple silicon and Intel)
in `dist/Gaze-<version>.zip` for GitHub Releases, signed ad hoc.

Handy while developing:

- `Gaze --selftest photo1.jpg photo2.jpg` checks recognition on still photos and prints how
  similar each pair is.
- `Gaze --render-card <folder>` saves the lock-screen card in each state as a PNG.
- `Gaze --render-docs docs` redraws this README's banner, GIFs and picture from the card's own
  shapes and springs (no screen recording needed).
- `Gaze --render-icon AppIcon.iconset` draws the app icon at every size; then
  `iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns`.
- `open build/Gaze.app --args --settings` opens Settings at launch.

Logs are in `~/Library/Logs/Gaze.log`. They never contain the password.

## Contributing

Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Please report security
problems privately, as [SECURITY.md](SECURITY.md) explains. Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Credits

Ideas and techniques were studied from these open-source projects:

- [Alistair77/FaceID-for-MacBook-macOS](https://github.com/Alistair77/FaceID-for-MacBook-macOS) (MIT): the SFace
  Core ML conversion bundled in `Resources/Models` and the face alignment.
- [SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) from OpenCV Zoo
  (Apache-2.0, see `Resources/Models/LICENSE-SFace`).
- [jonnyoo/glance](https://github.com/jonnyoo/glance) (MIT): sending keys straight to loginwindow and clearing the field.
- [lieolon/face_unloc](https://github.com/lieolon/face_unloc) (MIT): checking the focused field and loginwindow's signature.
- [louischarlesgendron-pixel/faceid](https://github.com/louischarlesgendron-pixel/faceid) (MIT) and
  [Lakr233/SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (MIT): showing a panel above the lock screen.
- [dr-apple/fakeid-for-mac](https://github.com/dr-apple/fakeid-for-mac): blink detection thresholds and attempt limits.
- [niw/HapticKey](https://github.com/niw/HapticKey) (MIT): clicking the trackpad's Taptic Engine.

## License

MIT, see [LICENSE](LICENSE). The bundled SFace model is Apache-2.0.
