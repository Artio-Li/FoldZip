#!/bin/zsh
set -eu
cd "${0:A:h}"
app="$PWD/build/FoldZip.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/cache
cp Resources/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Helpers"
cp Resources/7zip/7zz "$app/Contents/Helpers/7zz"
codesign --force --sign - "$app/Contents/Helpers/7zz"
mkdir -p "$app/Contents/Resources/7zip"
cp Resources/7zip/*.txt "$app/Contents/Resources/7zip/"
cp Resources/FoldZip.icns "$app/Contents/Resources/"
objects=()
for cpu in x86_64 arm64; do
  swiftc -O -target "${cpu}-apple-macos13.0" -module-cache-path build/cache -import-objc-header Sources/ArchiveBridge.h Sources/*.swift -larchive -o "build/FoldZip-$cpu"
  objects+=("build/FoldZip-$cpu")
done
lipo -create "${objects[@]}" -output "$app/Contents/MacOS/FoldZip"
codesign --force --sign - --identifier local.foldzip.app "$app"
codesign --verify --strict --all-architectures "$app"
echo "$app"
