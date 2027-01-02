# Pocket Studio

A multitrack recording studio for iPhone, built for lo-fi, shoegaze and experimental songs.

- `Core/`: timing, project files and the audio engine. Plain Swift, tested with `swift test --package-path Core`.
- `App/`: the iPhone app (iOS 26).
- `UITests/`: taps through every screen on the build server and keeps screenshots.

Every push to `main` builds an unsigned `PocketStudio.ipa` and attaches it to a release once all tests pass.

## Progress
1. Recording: done
2. Editing: done
3. Sound character: mixer, effects and presets done. Next: playing live through them, and freezing tracks
4. Instruments
5. Experimental
6. Finishing
