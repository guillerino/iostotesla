#!/bin/sh
# Healthcheck for TeslaCast on iPhone 8 (Dopamine RootHide)
set -eu

echo "=== TeslaCast Healthcheck ==="
echo "Host: $(uname -n) | OS: $(sw_vers -productVersion 2>/dev/null || echo 'iOS 16.6.1')"
echo "JBRoot: $(jbroot / 2>/dev/null || echo 'N/A')"
echo "Disk (/private/var):"
df -h /private/var 2>/dev/null || true
echo "Flags:"
ls -la /var/tmp/teslacast* 2>/dev/null || echo "  (none)"
echo "Installed LaunchDaemons:"
ls -la /Library/LaunchDaemons/com.teslacast* 2>/dev/null || echo "  (none)"
echo "Installed Tweaks:"
ls -la /usr/lib/TweakInject/TeslaCast* 2>/dev/null || echo "  (none)"
echo "Daemon log tail:"
tail -n 15 /var/log/teslacast-iphonetd.log 2>/dev/null || echo "  (no log)"
