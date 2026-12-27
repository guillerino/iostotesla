#!/bin/sh
# Complete reversible uninstallation of TeslaCast from Dopamine RootHide.
set -eu

echo "=== TeslaCast Full Uninstall ==="
rm -f /var/tmp/teslacast_keepawake.on /var/tmp/teslacast_audio_tap.on

for plist in /Library/LaunchDaemons/com.teslacast*.plist; do
  [ -f "$plist" ] || continue
  sudo launchctl bootout system "$plist" 2>/dev/null || sudo launchctl unload "$plist" 2>/dev/null || true
  sudo rm -f "$plist"
done

sudo killall teslacast-server-darwin-arm64 teslacast-server-ios-arm64 iphonetd 2>/dev/null || true
sudo dpkg -P com.teslacast.daemon com.teslacast.helper com.teslacast.audiotap 2>/dev/null || true
sudo rm -rf /opt/teslacast /etc/teslacast /var/log/teslacast* ~/teslacast-staging
sudo sbreload 2>/dev/null || true

echo "Uninstall complete. Remove TeslaCast.app manually from the Home Screen if installed."
