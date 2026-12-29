#!/bin/sh
set -eu

cd "$(dirname "$0")"
launch=true
if [ "${1:-}" = "--build-only" ]; then
    launch=false
    shift
fi
# Optimize the app for size and strip debug information and local linker symbols.
swift build -c release -Xswiftc -Osize -Xlinker -S -Xlinker -x "$@" --product LocalPDFEditor
bin_dir="$(swift build -c release "$@" --show-bin-path)"
app="$PWD/本地 PDF 编辑器.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "AppResources/Editor.icns" "$app/Contents/Resources/Editor.icns"
cp "AppResources/Info.plist" "$app/Contents/Info.plist"
for language in en zh-Hans; do
    mkdir -p "$app/Contents/Resources/$language.lproj"
    cp "AppResources/Localization/$language.lproj/"*.strings "$app/Contents/Resources/$language.lproj/"
done
cp "$bin_dir/LocalPDFEditor" "$app/Contents/MacOS/LocalPDFEditor"
# Seal the local bundle without an identity or a network timestamp.
cp "本地 PDF 编辑器使用手册.html" "$app/Contents/Resources/Manual.html"
codesign --force --sign - --timestamp=none "$app"

if [ "$launch" = true ]; then
    open "$app"
fi
