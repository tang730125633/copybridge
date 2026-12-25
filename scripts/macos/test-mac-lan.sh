#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/lan
xcrun swiftc -swift-version 5 -D MAC_LAN_TEST \
  apps/macos/CopyBridgeMacLAN.swift apps/macos/MacLANSession.swift \
  tests/platform/mac-lan-check.swift -o build/lan/mac-lan-check
build/lan/mac-lan-check
