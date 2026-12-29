#!/bin/zsh
# Builds build/Kitbag.app.
#   ./build.sh            release build
#   ./build.sh --debug    debug build (includes the snapshot helper)
#   ./build.sh --open     build, then open the app
#   ./build.sh --install  build, then copy it to ~/Applications
#   ./build.sh --package  build for Apple silicon and Intel, and zip it for a release
# Signs with Kitbag's own certificate if this Mac has its key, so that macOS knows the next version as the same
# app and keeps its permissions. Without it the app is signed ad hoc, which is fine for your own use.
# SIGN_IDENTITY names another certificate, or "-" for ad hoc.
set -euo pipefail
cd "${0:A:h}"

config=release
[[ " $* " == *" --debug "* ]] && config=debug
programs=(Kitbag kitbag-mcp kitbag-browser)
# By its fingerprint, because to macOS another one with the same name is another app.
certificate=88FE392DDCAD44E7A515B837AC58963533771470
identity=${SIGN_IDENTITY:--}
# It counts as "not trusted", so -v would leave it out.
[[ -z ${SIGN_IDENTITY:-} && $(security find-identity -p codesigning) == *$certificate* ]] && identity=$certificate
if [[ " $* " == *" --package "* && $identity == - && ${SIGN_IDENTITY:-} != - ]]; then
  echo "A release needs the certificate of Kitbag, or everybody has to allow the app again. SIGN_IDENTITY=- builds one without it." >&2
  exit 1
fi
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
codesign --force --sign "$identity" --identifier io.github.ace3.kitbag.mcp "$app/Contents/MacOS/kitbag-mcp"
codesign --force --sign "$identity" --identifier io.github.ace3.kitbag.browser "$app/Contents/MacOS/kitbag-browser"
codesign --force --sign "$identity" "$app"
[[ $identity == - ]] && echo "built $app, signed ad hoc" || echo "built $app, signed as $identity"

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
