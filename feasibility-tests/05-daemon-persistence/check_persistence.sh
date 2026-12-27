#!/bin/sh
# Feasibility Test 05: Verify RootHide LaunchDaemon persistence & always-on metrics
set -eu

JBROOT=$(jbroot / 2>/dev/null || echo "")
echo "=== TeslaCast Persistence Check ==="
echo "Date: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "JBROOT: $JBROOT"
echo "Uptime/Sysctl:"
sysctl -n hw.machine hw.memsize 2>/dev/null || true
echo "Free storage (/private/var):"
df -h /private/var 2>/dev/null || true
echo "LaunchDaemons installed:"
ls -la /Library/LaunchDaemons/com.teslacast* 2>/dev/null || echo "  (none installed yet)"
echo "Logs tail:"
tail -n 20 /var/log/teslacast-iphonetd.log 2>/dev/null || echo "  (no iphonetd log yet)"
