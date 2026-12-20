#!/usr/bin/env bash
# Build PatataTube with xtool (works on Linux). Writes an unsigned .ipa and
# prints its path. Usage: ios/xtool/build.sh [debug|release] [--sign]
#
# --sign also writes xtool/PatataTube-signed.ipa, signed with zsign using the
# Apple Development .p12 and the team development profile kept outside the
# repo in ~/.config/ios-signing (see README.md, Signing).
#
# Generates .gen/: an Info.plist without the $(VAR) placeholders Xcode fills
# in, and the asset catalog's images as loose PNGs that Image("Logo") finds in
# the main bundle (there is no actool off macOS).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
config=release
sign=false
for arg in "$@"; do
  case "$arg" in
    debug|release) config="$arg" ;;
    --sign) sign=true ;;
    *) echo "usage: $0 [debug|release] [--sign]" >&2; exit 2 ;;
  esac
done
app="$here/../PatataTube"

# Swift from swiftly. Its Ubuntu toolchain wants libncurses.so.6, which Arch
# names libncursesw.so.6; link it into the toolchain's own RUNPATH, since Swift
# Build drops LD_LIBRARY_PATH before running swiftc.
# shellcheck source=/dev/null
[ -f "$HOME/.local/share/swiftly/env.sh" ] && . "$HOME/.local/share/swiftly/env.sh"
if [ -e /usr/lib/libncursesw.so.6 ] && [ ! -e /usr/lib/libncurses.so.6 ]; then
  runpath="$(swiftly use --print-location)/usr/lib/swift/linux"
  [ -e "$runpath/libncurses.so.6" ] || ln -s /usr/lib/libncursesw.so.6 "$runpath/libncurses.so.6"
fi

gen="$here/.gen"
rm -rf "$gen" && mkdir -p "$gen"

marketing=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' "$app/project.yml")
build=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\(.*\)"/\1/p' "$app/project.yml")

python3 -I - "$app/Sources/Info.plist" "$gen/Info.plist" "$marketing" "$build" <<'PY'
import plistlib, sys
src, dst, marketing, build = sys.argv[1:]
with open(src, "rb") as f:
    info = plistlib.load(f)
# xtool sets the bundle identity itself; a storyboard can't be compiled here.
for key in ("CFBundleDevelopmentRegion", "CFBundleExecutable", "CFBundleIdentifier",
            "CFBundleName", "CFBundlePackageType", "UILaunchStoryboardName"):
    info.pop(key, None)
info["CFBundleShortVersionString"] = marketing
info["CFBundleVersion"] = build
info["CFBundleDisplayName"] = "PatataTube"
info["UILaunchScreen"] = {"UIColorName": "", "UIImageName": ""}
# Build-time URLs ./deploy injects; empty here, as in any non-deploy build.
info["PatataTubeOTAManifestURL"] = ""
info["PatataTubeDevLogURL"] = ""
with open(dst, "wb") as f:
    plistlib.dump(info, f)
PY

assets="$app/Sources/Assets.xcassets"
for name in Logo Autoplay; do
  lower=$(echo "$name" | tr '[:upper:]' '[:lower:]')
  cp "$assets/$name.imageset/$lower.png" "$gen/$name.png"
  cp "$assets/$name.imageset/$lower@2x.png" "$gen/$name@2x.png"
  cp "$assets/$name.imageset/$lower@3x.png" "$gen/$name@3x.png"
done

cd "$here"
xtool dev build --configuration "$config"

# xtool embeds a static xcframework (Sentry's) in Frameworks/ as if it were
# dynamic. Its code is already linked into the app binary, and an ar archive
# in Frameworks/ is not a loadable Mach-O: zsign refuses to sign it and iOS
# may refuse to install it. Drop those, then package the .ipa ourselves.
python3 -I - "$here/xtool/PatataTube.app" "$here/xtool/PatataTube.ipa" <<'PY'
import os, plistlib, shutil, struct, sys, zipfile
app, ipa = sys.argv[1:]

def is_static_archive(path):
    with open(path, "rb") as f:
        data = f.read(8)
        if data.startswith(b"!<arch>"):
            return True
        if data[:4] != b"\xca\xfe\xba\xbe":  # FAT_MAGIC (big-endian)
            return False
        (count,) = struct.unpack(">I", data[4:8])
        for i in range(count):
            f.seek(8 + i * 20)
            _, _, offset, _, _ = struct.unpack(">5I", f.read(20))
            f.seek(offset)
            if not f.read(7) == b"!<arch>":
                return False
        return count > 0

fw_dir = os.path.join(app, "Frameworks")
for fw in sorted(os.listdir(fw_dir)) if os.path.isdir(fw_dir) else []:
    path = os.path.join(fw_dir, fw)
    with open(os.path.join(path, "Info.plist"), "rb") as f:
        exe = plistlib.load(f).get("CFBundleExecutable", fw.removesuffix(".framework"))
    if is_static_archive(os.path.join(path, exe)):
        print(f"Dropping static framework {fw}")
        shutil.rmtree(path)
if os.path.isdir(fw_dir) and not os.listdir(fw_dir):
    os.rmdir(fw_dir)
if os.path.exists(ipa):
    os.remove(ipa)
root = os.path.dirname(app)
with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as z:
    for dirpath, _, files in os.walk(app):
        for name in files:
            full = os.path.join(dirpath, name)
            z.write(full, os.path.join("Payload", os.path.relpath(full, root)))
print(f"Wrote to {ipa}")
PY

if $sign; then
  signing="$HOME/.config/ios-signing"
  zsign -k "$signing/apple-development.p12" -p "$(cat "$signing/p12-password")" \
    -m "$signing/profiles/com.patatatube.app.mobileprovision" \
    -o "$here/xtool/PatataTube-signed.ipa" "$here/xtool/PatataTube.ipa"
  echo "Signed: $here/xtool/PatataTube-signed.ipa"
fi
