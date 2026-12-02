#!/bin/zsh
set -eu
cd "${0:A:h}"

app="$PWD/build/FoldZip.app"
codesign --verify --deep --strict --all-architectures "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
output="$PWD/build/FoldZip-${version}-macOS.dmg"
stage=$(mktemp -d "$PWD/build/.FoldZip-dmg.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

volume="$stage/volume"
mkdir "$volume"
ditto --norsrc --noextattr "$app" "$volume/FoldZip.app"
codesign --verify --deep --strict --all-architectures "$volume/FoldZip.app"

# Always install into /Applications, even if a development copy exists elsewhere.
pkgbuild --analyze --root "$volume" "$stage/components.plist"
plutil -replace 0.BundleIsRelocatable -bool false "$stage/components.plist"
pkgbuild --root "$volume" --component-plist "$stage/components.plist" \
  --identifier local.foldzip.app.installer --version "$version" \
  --install-location /Applications "$stage/installer.pkg"
mv "$stage/installer.pkg" "$volume/安装 FoldZip.pkg"
ln -s /Applications "$volume/Applications"

hdiutil makehybrid -hfs -hfs-volume-name FoldZip -hfs-openfolder "$volume" \
  -o "$stage/volume.dmg" "$volume"
hdiutil convert "$stage/volume.dmg" -format UDZO -o "$stage/compressed.dmg"
hdiutil verify "$stage/compressed.dmg"
mv "$stage/compressed.dmg" "$output"
echo "$output"
