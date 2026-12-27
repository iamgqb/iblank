#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build dist
xcodebuild -quiet -project iblank.xcodeproj -scheme iblank -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$PWD/.build/DerivedData" build
app="$PWD/.build/DerivedData/Build/Products/Release/iblank.app"
codesign --verify --deep --strict "$app"
if [[ -e "$app/Contents/PlugIns/iblankTests.xctest" ]]; then
  print -u2 "发现测试插件。请清理 Release 产物后重新构建。"
  exit 1
fi
stage="$(mktemp -d "$PWD/.build/archive.XXXXXX")"
trap 'rm -f "$stage/iblank.zip"; rmdir "$stage"' EXIT
ditto -c -k --keepParent "$app" "$stage/iblank.zip"
mv -f "$stage/iblank.zip" dist/iblank.zip
print "应用位于 $app"
print "压缩包位于 $PWD/dist/iblank.zip"
