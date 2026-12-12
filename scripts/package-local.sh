#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
mkdir -p build
work_dir=$(mktemp -d "$PWD/build/.package.XXXXXXXX")
mount_dir="$work_dir/mounted"
mounted=false

cleanup() {
    if [[ "$mounted" == true ]] && ! hdiutil detach "$mount_dir"; then
        printf 'Could not eject the verification image at %s\n' "$mount_dir" >&2
        return 1
    fi
    rm -rf -- "$work_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

archive="$work_dir/TuneBar.xcarchive"
zip="$work_dir/TuneBar-local.zip"
dmg="$work_dir/TuneBar-local.dmg"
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

staging="$work_dir/dmg-contents"
mkdir "$staging" "$mount_dir"
ditto "$app" "$staging/TuneBar.app"
ln -s /Applications "$staging/Applications"
hdiutil create -srcfolder "$staging" -volname TuneBar -fs HFS+ -format UDZO "$dmg"
hdiutil verify "$dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$dmg"
mounted=true
codesign --verify --deep --strict "$mount_dir/TuneBar.app"
cmp "$work_dir/check/TuneBar.app/Contents/MacOS/TuneBar" "$mount_dir/TuneBar.app/Contents/MacOS/TuneBar"
if [[ ! -L "$mount_dir/Applications" || "$(readlink "$mount_dir/Applications")" != /Applications ]]; then
    printf 'The Applications shortcut is missing or invalid.\n' >&2
    exit 1
fi
hdiutil detach "$mount_dir"
mounted=false

(
    cd "$work_dir"
    for package in TuneBar-local.zip TuneBar-local.dmg; do
        shasum -a 256 "$package" > "$package.sha256"
        shasum -a 256 -c "$package.sha256"
    done
)
for package in TuneBar-local.zip TuneBar-local.dmg; do
    mv -f "$work_dir/$package" "$work_dir/$package.sha256" build/
    printf 'Package: %s\n' "$PWD/build/$package"
    cat "build/$package.sha256"
done
