#!/bin/bash
# Remove Mona completely: app, driver, login agent, CLI link, settings, log and
# microphone permission. Usage: ./uninstall.sh [--keep-config]
# Also bundled in Mona.app and run by the menu item "Uninstall Mona…".
set -uo pipefail
KEEP=0; [[ "${1:-}" == "--keep-config" ]] && KEEP=1
if [[ $EUID -ne 0 ]]; then exec sudo MONA_USER="$USER" /bin/bash "$0" "$@"; fi

LABEL="com.github.mona.bridge"
USER_NAME="${MONA_USER:-${SUDO_USER:-$(stat -f%Su /dev/console)}}"
USER_ID=$(id -u "$USER_NAME" 2>/dev/null || echo "")

echo "==> Stopping Mona"
[[ -n "$USER_ID" ]] && launchctl bootout "gui/$USER_ID/$LABEL" 2>/dev/null
pkill -x mona 2>/dev/null

echo "==> Removing files"
rm -f "/Library/LaunchAgents/$LABEL.plist"
if [[ -L /usr/local/bin/mona && "$(readlink /usr/local/bin/mona)" == *"Mona.app/Contents/MacOS/mona" ]]; then rm -f /usr/local/bin/mona; fi
rm -rf /Applications/Mona.app /Library/Audio/Plug-Ins/HAL/Mona.driver "/Library/Application Support/Mona"

if [[ $KEEP -eq 0 && -n "$USER_ID" && "$USER_NAME" != root ]]; then
  HOME_DIR=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
  echo "==> Removing settings of $USER_NAME"
  rm -rf "$HOME_DIR/.config/mona" "$HOME_DIR/Library/Logs/Mona.log"
  sudo -u "$USER_NAME" tccutil reset Microphone "$LABEL" >/dev/null 2>&1
fi

echo "==> Restarting coreaudiod"
killall coreaudiod 2>/dev/null || launchctl kickstart -k system/com.apple.audio.coreaudiod
sleep 2
left=0
for p in /Applications/Mona.app /Library/Audio/Plug-Ins/HAL/Mona.driver "/Library/LaunchAgents/$LABEL.plist"; do
  [[ -e "$p" ]] && { echo "still present: $p"; left=1; }
done
[[ $left -eq 0 ]] && echo "Mona fully removed." || exit 1
