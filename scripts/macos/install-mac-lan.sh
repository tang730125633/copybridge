#!/bin/bash
# Run locally as the logged-in GUI user. This never edits SSH or network settings.
set -eu
umask 077
if ! { [ "$#" -eq 2 ] && [ "$2" = --listen ]; } &&
   ! { [ "$#" -eq 4 ] && [ "$2" = --connect ]; }; then
  echo 'Usage: install-mac-lan.sh APP (--listen | --connect PRIVATE_IPV4 LOGIN)' >&2
  exit 2
fi
if [ "$(id -u)" = 0 ] || [ "$(stat -f %Su /dev/console)" != "$(id -un)" ]; then
  echo 'Run from the logged-in desktop without sudo.' >&2
  exit 1
fi

source_app=$1
shift
label=local.copybridge.maclan
domain="gui/$(id -u)"
root="$HOME/Library/Application Support/CopyBridgeMacLAN"
plist="$HOME/Library/LaunchAgents/$label.plist"
app="$HOME/Applications/CopyBridgeMacLAN.app"
binary="$source_app/Contents/MacOS/CopyBridgeMacLAN"

for path in "$plist" "$root" "$app"; do
  if [ -e "$path" ] || [ -L "$path" ]; then
    echo 'Existing Mac LAN installation found. See docs/MAC_LAN.md before reinstalling.' >&2
    exit 1
  fi
done
if launchctl print "$domain/$label" >/dev/null 2>&1; then
  echo 'A Mac LAN agent is already loaded.' >&2
  exit 1
fi
codesign --verify --strict "$source_app"
lipo "$binary" -verify_arch "$(uname -m)"
if [ "$1" = --connect ]; then
  for file in "$HOME/.ssh/copybridge_maclan" "$HOME/.ssh/copybridge_maclan_known_hosts"; do
    if [ ! -f "$file" ] || [ ! -s "$file" ] || [ ! -r "$file" ]; then
      echo 'Prepare the dedicated identity and verified host key first. See docs/MAC_LAN.md.' >&2
      exit 1
    fi
  done
fi

# Validate roles and arguments before creating anything. Foundation escapes XML paths.
agent=$("$binary" --print-agent "$@")
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/Library/Application Support"
mkdir -m 700 "$root"
mkdir "$app"
ditto "$source_app" "$app"
codesign --verify --strict "$app"
set -C
printf '%s\n' "$agent" > "$plist"
plutil -lint "$plist"
launchctl bootstrap "$domain" "$plist"
echo 'Agent registered. Check events.log on both Macs for CONNECTED.'
