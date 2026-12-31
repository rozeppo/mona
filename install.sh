#!/bin/bash
# Install Mona from source. Usage: ./install.sh [--device "<name|uid>"] [--channel N] [--mix N] [--gain dB]
# Builds (make), then installs the same files as the installer package:
#   /Applications/Mona.app, /Library/Audio/Plug-Ins/HAL/Mona.driver,
#   /Library/LaunchAgents/com.github.mona.bridge.plist, /usr/local/bin/mona (symlink)
set -euo pipefail
cd "$(dirname "$0")"

if [[ $EUID -ne 0 ]]; then
  make
  exec sudo MONA_USER="$USER" "$0" "$@"
fi
export MONA_USER="${MONA_USER:-${SUDO_USER:-}}"
[[ -n "$MONA_USER" && "$MONA_USER" != root ]] || { echo "Run ./install.sh from your own account (it asks for sudo)."; exit 1; }
[[ -d build.noindex/Mona.driver && -d build.noindex/Mona.app ]] || { echo "Build first: make"; exit 1; }
codesign --verify --deep build.noindex/Mona.driver build.noindex/Mona.app

echo "==> Stopping the previous version"
packaging/scripts/preinstall

echo "==> Copying files"
ditto build.noindex/Mona.app /Applications/Mona.app
ditto build.noindex/Mona.driver /Library/Audio/Plug-Ins/HAL/Mona.driver
install -m 644 packaging/com.github.mona.bridge.plist /Library/LaunchAgents/com.github.mona.bridge.plist
chown -R root:wheel /Applications/Mona.app /Library/Audio/Plug-Ins/HAL/Mona.driver /Library/LaunchAgents/com.github.mona.bridge.plist
chmod -R go-w /Applications/Mona.app /Library/Audio/Plug-Ins/HAL/Mona.driver

echo "==> Loading the driver and starting Mona"
packaging/scripts/postinstall

if [[ $# -gt 0 ]]; then
  sudo -u "$MONA_USER" /usr/local/bin/mona set "$@"
fi
echo
sudo -u "$MONA_USER" /usr/local/bin/mona status | head -4
cat <<MSG

Mona is installed: look for its icon in the menu bar (pick your interface and channel there).
In Discord: Settings -> Voice & Video -> Input Device -> "Mona".
Uninstall: menu bar icon -> "Uninstall Mona…", or ./uninstall.sh
MSG
