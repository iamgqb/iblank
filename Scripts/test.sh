#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
buildFlags=(-configuration Debug -derivedDataPath "$PWD/.build/DerivedData")
if [[ "${1:-}" == "--optimized" ]]; then
  # 临时签名的宿主和 XCTest 插件没有开发团队 ID。只调整隔离目录中的测试宿主。
  buildFlags=(-configuration Release -derivedDataPath "$PWD/.build/ReleaseTests"
           ENABLE_TESTABILITY=YES ENABLE_HARDENED_RUNTIME=NO ONLY_ACTIVE_ARCH=YES)
fi
xcodebuild -project iblank.xcodeproj -scheme iblank \
  -destination "platform=macOS,arch=$(uname -m)" "${buildFlags[@]}" test
