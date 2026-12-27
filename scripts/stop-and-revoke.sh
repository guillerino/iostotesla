#!/bin/sh
# Stop TeslaCast services cleanly and revoke active session token immediately.
set -eu

echo "Stopping TeslaCast services..."
rm -f /var/tmp/teslacast_keepawake.on /var/tmp/teslacast_audio_tap.on

if [ -f /Library/LaunchDaemons/com.teslacast.daemon.plist ]; then
  sudo launchctl bootout system /Library/LaunchDaemons/com.teslacast.daemon.plist 2>/dev/null || \
    sudo launchctl unload /Library/LaunchDaemons/com.teslacast.daemon.plist 2>/dev/null || true
fi

sudo killall teslacast-server-darwin-arm64 2>/dev/null || true
sudo killall teslacast-server-ios-arm64 2>/dev/null || true
sudo killall iphonetd 2>/dev/null || true

if [ -f /etc/teslacast/server.env ]; then
  sudo rm -f /etc/teslacast/server.env
  echo "Removed /etc/teslacast/server.env (token revoked)."
fi

echo "Done. TeslaCast is stopped and access is revoked."
