#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -swift-version 5 -O -whole-module-optimization \
  iblank/App/{Preferences,Shortcut}.swift iblank/Clipboard/*.swift \
  iblank/Launcher/*.swift iblank/Translation/*.swift iblank/Views/{PanelParts,TranslationText,TranslationView}.swift \
  Scripts/Benchmark/main.swift \
  -o .build/iblank-benchmark
fixtures="$(mktemp -d "$PWD/.build/fixtures.XXXXXX")"
trap 'rm -f "$fixtures/0.png" "$fixtures/1.png"; rmdir "$fixtures"' EXIT
.build/iblank-benchmark --prepare-images "$fixtures"
.build/iblank-benchmark "${1:-300}" "$fixtures"
