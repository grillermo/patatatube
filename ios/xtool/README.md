# Building PatataTube with xtool

The same app as `ios/PatataTube`, packaged for [xtool](https://github.com/xtool-org/xtool)
so it builds on Linux (first built on PC-linux, 2026-12-11). `Sources/PatataTube` is a
symlink to `../PatataTube/Sources`, so there is one copy of the code.

    ios/xtool/build.sh            # release; writes ios/xtool/xtool/PatataTube.ipa (unsigned)
    ios/xtool/build.sh --sign     # also writes xtool/PatataTube-signed.ipa (development-signed)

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

`build.sh --sign` signs the `.ipa` on Linux with [zsign](https://github.com/zhlynn/zsign)
(`~/.local/bin/zsign`), using files kept outside the repo in `~/.config/ios-signing/` (700):

- `apple-development.p12`: the Apple Development certificate and key, exported from a Mac's
  keychain. Keychain Access exports with RC2-40, which OpenSSL 3 (and so zsign) rejects;
  re-encrypt it with AES (`openssl pkcs12 -legacy` to read, `-export -keypbe AES-256-CBC
  -certpbe AES-256-CBC` to write).
- `p12-password`: its password.
- `profiles/com.patatatube.app.mobileprovision`: the team development profile. zsign takes
  the entitlements from it. A newly registered device needs a regenerated profile (any Xcode
  build with automatic signing on a Mac), copied here.

This is development signing: the build installs over the air only on the registered devices.
Published as `https://files.chiq.me/files/patatatube-xtool-install.html`, separate
from the `./deploy` OTA files.
