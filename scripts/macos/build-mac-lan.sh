#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
out=build/lan
mkdir -p "$out"
for arch in arm64 x86_64; do
  app="$out/$arch/CopyBridgeMacLAN.app"
  mkdir -p "$app/Contents/MacOS"
  xcrun swiftc -swift-version 5 -target "$arch-apple-macos14.0" apps/macos/CopyBridgeMacLAN.swift apps/macos/MacLANSession.swift -o "$app/Contents/MacOS/CopyBridgeMacLAN"
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.copybridge.maclan</string>
<key>CFBundleExecutable</key><string>CopyBridgeMacLAN</string>
<key>CFBundleName</key><string>CopyBridge Mac LAN</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSLocalNetworkUsageDescription</key><string>在已通过 SSH 配对的两台 Mac 之间同步新复制的文字与图片。</string>
</dict></plist>' > "$app/Contents/Info.plist"
  codesign --force --sign - "$app"
  codesign --verify --strict "$app"
  file "$app/Contents/MacOS/CopyBridgeMacLAN"
done
