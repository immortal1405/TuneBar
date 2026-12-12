#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
mkdir -p build
work_dir=$(mktemp -d "$PWD/build/.package.XXXXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT

archive="$work_dir/TuneBar.xcarchive"
zip="$work_dir/TuneBar-local.zip"
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work_dir/DerivedData" \
    -archivePath "$archive" ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual archive

app="$archive/Products/Applications/TuneBar.app"
codesign --verify --deep --strict "$app"
architectures=" $(lipo -archs "$app/Contents/MacOS/TuneBar") "
if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
    printf 'Expected a universal app, got:%s\n' "$architectures" >&2
    exit 1
fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

ditto -x -k "$zip" "$work_dir/check"
codesign --verify --deep --strict "$work_dir/check/TuneBar.app"
mv -f "$zip" build/TuneBar-local.zip
(cd build && shasum -a 256 TuneBar-local.zip > TuneBar-local.zip.sha256)
printf 'Package: %s\n' "$PWD/build/TuneBar-local.zip"
cat build/TuneBar-local.zip.sha256
