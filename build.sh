#!/bin/zsh
# Builds build/SSH Editor.app, signed ad hoc.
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
arch=()
[[ " $* " == *" --package "* ]] && arch=(--arch arm64 --arch x86_64)
swift build -c $config $arch --product SSHEditor
swift build -c $config $arch --product ssheditor-mcp
swift build -c $config $arch --product ssheditor-browser

app="build/SSH Editor.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
products=$(swift build -c $config $arch --show-bin-path)
cp "$products/SSHEditor" "$products/ssheditor-mcp" "$products/ssheditor-browser" "$app/Contents/MacOS/"
# Debug symbols name the folder this was built in.
[[ $config == release ]] && strip -S "$app/Contents/MacOS/SSHEditor" "$app/Contents/MacOS/ssheditor-mcp" "$app/Contents/MacOS/ssheditor-browser"
cp Info.plist "$app/Contents/Info.plist"
cp LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R Extension "$app/Contents/Resources/Extension"
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier io.github.ace3.ssheditor.mcp "$app/Contents/MacOS/ssheditor-mcp"
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier io.github.ace3.ssheditor.browser "$app/Contents/MacOS/ssheditor-browser"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "built $app"

if [[ " $* " == *" --install "* ]]; then
  target="$HOME/Applications/SSH Editor.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$target"
  cp -R "$app" "$target"
  app=$target
  echo "installed $target"
fi
if [[ " $* " == *" --package "* ]]; then
  # Without extended attributes, which can hold facts about this Mac.
  (cd build && rm -f SSH-Editor.zip SSH-Editor.zip.sha256 && ditto -c -k --norsrc --noextattr --noacl --keepParent "SSH Editor.app" SSH-Editor.zip && shasum -a 256 SSH-Editor.zip > SSH-Editor.zip.sha256)
  echo "packaged build/SSH-Editor.zip"
fi
if [[ " $* " == *" --open "* ]]; then open "$app"; fi
