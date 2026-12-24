# Contributing

Thanks for helping. Gaze is small on purpose, so a short issue describing the idea before a large
change saves everyone time.

## Building and testing

You only need the Command Line Tools (`xcode-select --install`), not Xcode.

```sh
swift test                  # the matching rules and the GIF writer
scripts/build.sh debug      # build/Gaze.app, signed with your Apple Development certificate if you have one
open build/Gaze.app --args --settings
```

Logs are in `~/Library/Logs/Gaze.log`. Changes to scanning, the lock-screen card or typing the
password can only really be checked on the lock screen: press ⌃⌘Q, look away, and look back.
`Gaze --render-card <folder>` saves the card in each state as a PNG, and `Gaze --render-docs docs`
redraws the README's pictures.

## Style

- Comments explain why, in plain English. Names say what something is.
- Keep the app free of dependencies beyond macOS itself.
- Private frameworks are looked up at run time, so Gaze keeps working without them if macOS changes.
- Never log the password, and never send anything off the Mac.

## Pull requests

Keep each one to a single change, say how you tested it, and run `swift test` first. GitHub Actions
builds and tests every pull request.
