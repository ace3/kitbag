#!/bin/zsh
# Builds build/Kitbag.app, signed ad hoc.
#   ./build.sh            release build
#   ./build.sh --debug    debug build (includes the snapshot helper)
#   ./build.sh --open     build, then open the app
#   ./build.sh --install  build, then copy it to ~/Applications
#   ./build.sh --package  build for Apple silicon and Intel, and zip it for a release
# SIGN_IDENTITY names a signing certificate; the default is ad hoc.
set -euo pipefail
cd "${0:A:h}"

config=release
[[ " $* " == *" --debug "* ]] && config=debug
programs=(Kitbag kitbag-mcp kitbag-browser)
archs=($(uname -m))
[[ " $* " == *" --package "* ]] && archs=(arm64 x86_64)
# One at a time: for several at once Swift uses another build system, which fails on SwiftTerm's plugin.
for arch in $archs; do
  for program in $programs; do swift build -c $config --arch $arch --product $program; done
done

app="build/Kitbag.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
for program in $programs; do
  parts=()
  for arch in $archs; do parts+=("$(swift build -c $config --arch $arch --show-bin-path)/$program"); done
  lipo -create $parts -output "$app/Contents/MacOS/$program"
done
# Debug symbols name the folder this was built in.
[[ $config == release ]] && strip -S "$app"/Contents/MacOS/*
cp Info.plist "$app/Contents/Info.plist"
cp LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R Extension "$app/Contents/Resources/Extension"
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier io.github.ace3.kitbag.mcp "$app/Contents/MacOS/kitbag-mcp"
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier io.github.ace3.kitbag.browser "$app/Contents/MacOS/kitbag-browser"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "built $app"

if [[ " $* " == *" --install "* ]]; then
  target="$HOME/Applications/Kitbag.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$target"
  cp -R "$app" "$target"
  app=$target
  echo "installed $target"
fi
if [[ " $* " == *" --package "* ]]; then
  # Without extended attributes, which can hold facts about this Mac.
  (cd build && rm -f Kitbag.zip Kitbag.zip.sha256 && ditto -c -k --norsrc --noextattr --noacl --keepParent "Kitbag.app" Kitbag.zip && shasum -a 256 Kitbag.zip > Kitbag.zip.sha256)
  echo "packaged build/Kitbag.zip"
fi
if [[ " $* " == *" --open "* ]]; then open "$app"; fi
