# Security

Gaze types your Mac password for you, so security problems matter. Thank you for reporting them
privately first.

## Reporting a problem

Open the repository's **Security** tab and choose **Report a vulnerability**. Please don't open a
public issue for anything that could help someone unlock a Mac that isn't theirs. Include the macOS
version, the Mac, what you did, and the lines from `~/Library/Logs/Gaze.log` around it (the log
never contains the password).

Only the latest release and `main` get fixes.

## What Gaze protects, and what it doesn't

- Your password and face template stay in your login keychain, readable only by Gaze's own code
  signature. The password is checked against your account before it's saved.
- Keys go only to the lock screen's process (`loginwindow`, checked by its Apple signature), and only
  while the screen is locked. Nothing is sent over the network.
- After 5 scans that saw a face that wasn't yours, Gaze stops for the rest of that lock, until you
  unlock another way. It pauses if macOS refuses the saved password twice.
- Face recognition with a normal webcam is weaker than a password or Touch ID. With "Require a
  blink" off, a clear photo of you could unlock the Mac; with it on, a video or a look-alike still
  might. These are known limits, not vulnerabilities, but ideas to narrow them are welcome.

Something that gets around one of the protections above, reads the saved password or face from
outside Gaze, or makes Gaze type somewhere other than the lock screen is a vulnerability.
