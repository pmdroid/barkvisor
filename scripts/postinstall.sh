#!/bin/bash
set -e

# Appliance LaunchDaemon runs as root. Do not create a dedicated daemon user.
# Data dirs are owned by root. Leftover system users from older pkgs are
# removed only by scripts/uninstall.sh --purge.

OUTCOME_FILE="${BARKVISOR_OUTCOME_FILE:-/var/lib/barkvisor/update-outcome.json}"
HEALTH_URL="http://127.0.0.1:7777/api/health"

# Succeeds once launchd runs dev.barkvisor and it answers /api/health.
# status and apiVersion come from ProcessHealthStatus. The value of status is
# not checked: a Mac without QEMU still has a working console.
service_ready() {
    launchctl print system/dev.barkvisor 2>/dev/null | grep -q 'state = running' || return 1
    local body
    body="$(curl -sS --max-time 2 "$HEALTH_URL" 2>/dev/null)" || return 1
    printf '%s' "$body" | grep -q '"status"' && printf '%s' "$body" | grep -q '"apiVersion"'
}

# The console shows this file when an update fails and BarkVisor answers later.
check_service() {
    local _
    rm -f "$OUTCOME_FILE"
    for _ in $(seq 1 "${BARKVISOR_HEALTH_ATTEMPTS:-60}"); do
        if service_ready; then
            return 0
        fi
        sleep "${BARKVISOR_HEALTH_SLEEP:-1}"
    done
    printf '%s\n' '{"status":"failed","detail":"BarkVisor did not start after the package was installed. See /var/log/barkvisor/server.err."}' >"$OUTCOME_FILE"
    echo "BarkVisor was installed but did not start. See /var/log/barkvisor/server.err." >&2
    return 1
}

if [ "${1:-}" = "--check" ]; then
    check_service
    exit 0
fi

# --- Create directories ---
mkdir -p /var/lib/barkvisor/backups
mkdir -p /var/lib/barkvisor/firmware
mkdir -p /var/lib/barkvisor/images
mkdir -p /var/lib/barkvisor/disks
mkdir -p /var/lib/barkvisor/cloud-init
mkdir -p /var/lib/barkvisor/efivars
mkdir -p /var/lib/barkvisor/monitor
mkdir -p /var/lib/barkvisor/tus-uploads
mkdir -p /var/lib/barkvisor/pids
mkdir -p /var/lib/barkvisor/console
mkdir -p /var/log/barkvisor
mkdir -p /var/run/barkvisor

chmod 0755 /var/lib/barkvisor /var/log/barkvisor
chmod 0700 /var/run/barkvisor

# --- Clean up downloaded update packages ---
rm -f /var/lib/barkvisor/updates/*.pkg

# --- Fix dylib rpaths for bundled binaries ---
for bin in /usr/local/libexec/barkvisor/*; do
    [ -x "$bin" ] || continue
    install_name_tool -add_rpath /usr/local/lib/barkvisor "$bin" 2>/dev/null || true
done

# --- Drop leftover privileged helper from older pkgs (PAS-294) ---
launchctl bootout system/dev.barkvisor.helper 2>/dev/null || true
rm -f /Library/LaunchDaemons/dev.barkvisor.helper.plist
rm -f /Library/PrivilegedHelperTools/dev.barkvisor.helper
rm -f /usr/local/libexec/dev.barkvisor.helper
rm -f /usr/local/libexec/barkvisor/dev.barkvisor.helper
rm -f /usr/local/libexec/BarkVisorHelper
rm -f /usr/local/libexec/barkvisor/BarkVisorHelper

# --- Unload every BarkVisor LaunchDaemon ---
# Builds of main after alpha.13 ran dev.barkvisor.daemon and dev.barkvisor.server.
for label in dev.barkvisor.server dev.barkvisor.daemon dev.barkvisor; do
    launchctl bootout "system/$label" 2>/dev/null || true
    # Wait for it to fully unload before re-bootstrapping.
    for _ in $(seq 1 30); do
        if ! launchctl print "system/$label" &>/dev/null; then
            break
        fi
        sleep 1
    done
done
rm -f /Library/LaunchDaemons/dev.barkvisor.daemon.plist
rm -f /Library/LaunchDaemons/dev.barkvisor.server.plist
rm -f /usr/local/libexec/barkvisor/pkg-service-handoff.sh
rm -f /var/lib/barkvisor/service-handoff.log

# --- Load the service ---

launchctl bootstrap system /Library/LaunchDaemons/dev.barkvisor.plist
check_service

echo ""
echo "========================================="
echo "  BarkVisor is installed and running."
echo "  Open http://localhost:7777 to complete setup."
echo "========================================="
