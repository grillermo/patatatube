# Building PatataTube with xtool

The same app as `ios/PatataTube`, packaged for [xtool](https://github.com/xtool-org/xtool)
so it builds on Linux (first built on PC-linux, 2026-12-11). `Sources/PatataTube` is a
symlink to `../PatataTube/Sources`, so there is one copy of the code.

    ios/xtool/build.sh            # release; writes ios/xtool/xtool/PatataTube.ipa (unsigned)

What differs from the Xcode build: no `actool`/`ibtool` off macOS, so `build.sh` turns
the asset catalog's images into loose PNGs (found by `Image("Logo")`) and the Info.plist
into a static one with a plain `UILaunchScreen` instead of `LaunchScreen.storyboard`.
`PatataTubeOTAManifestURL` is empty, so there is no Install Latest quick action.

## One-time setup (Linux)

- Swift 6.4 via swiftly (`swiftly install 6.4.2`); on Arch use `--platform ubuntu24.04`.
  `build.sh` links `libncursesw.so.6` as `libncurses.so.6` into the toolchain.
- `xtool` AppImage in `~/.local/bin`.
- The Darwin SDK: `xtool sdk install --slim <Xcode.app>`. An `Xcode.app` copied from a Mac
  (`rsync -a immunemac:/Applications/Xcode.app .`) works instead of `Xcode.xip`.

## Signing

The `.ipa` is unsigned. It was signed on the immunemac with the Apple Development identity
and the `com.patatatube.app` team development profile (`codesign` the embedded
`Sentry.framework`, then the app with `application-identifier`, `team-identifier`,
`get-task-allow` and `keychain-access-groups` entitlements). Run `codesign` inside the
immunemac's tmux, not plain SSH, where the keychain answers `errSecInternalComponent`.
Published as `https://files.chiq.me/files/patatatube-xtool-install.html`, separate
from the `./deploy` OTA files.
