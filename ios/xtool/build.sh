#!/usr/bin/env bash
# Build PatataTube with xtool (works on Linux). Writes an unsigned .ipa and
# prints its path. Usage: ios/xtool/build.sh [debug|release]
#
# Generates .gen/: an Info.plist without the $(VAR) placeholders Xcode fills
# in, and the asset catalog's images as loose PNGs that Image("Logo") finds in
# the main bundle (there is no actool off macOS).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
config="${1:-release}"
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
xtool dev build --ipa --configuration "$config"
