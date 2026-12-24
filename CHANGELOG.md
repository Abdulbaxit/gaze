# Changelog

## Unreleased

**Fixed**
- Builds for Apple silicon: an ambiguous `cos` in the card's spinner stopped the arm64 build.
- With "Require a blink" on, eyes shut for longer than 0.7 seconds (or looking down) could still
  count as a blink once they opened. Gaze now waits for your eyes to open before it watches again.

**Project**
- Tests for face matching, learning, setup, blinks and the GIF writer (`swift test`).
- GitHub Actions builds and tests every push and pull request.
- `scripts/release.sh` builds a universal download for Apple silicon and Intel.
- An app icon, a security policy, contributing notes and issue templates.

## 0.1.0

The first release.

**Unlock by looking**
- Lock the Mac, come back, and Gaze recognizes your face with the built-in camera and types your
  password into the lock screen. Everything runs on your Mac with Apple's Vision and the SFace model.
- Scans when the display wakes or you press a key, and by itself for up to 2 minutes after you lock
  (up to 3 tries), then rests the camera to save battery.
- Three strictness levels and an optional blink check.

**A Face ID-style card on the lock screen**
- Looking for you, a spinning ring while checking, a green tick with "Welcome back", a frown and a
  shake when it isn't you, and "Use your finger" once the camera rests.
- Apple Pay's chime or one of 15 other sounds at your volume, and trackpad taps.

**Smarter over time**
- Learns new looks of you (glasses, low light) after it unlocks, up to 15, and from near misses you
  confirm with your password.
- Lights your face in the dark with a warm glow around the screen.

**Settings**
- Tabs for General, Face, Password and Sounds, opened from the menu bar icon.
