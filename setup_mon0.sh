#!/usr/bin/env bash
# setup_mon0.sh — Set up a Wi-Fi monitor interface and open Wireshark.
#
# Usage: sudo ./setup_mon0.sh
#   (or: sudo /usr/local/sbin/setup_mon0.sh after installing)
#
# Run this script after plugging in the sniffer USB adapter.
# It creates mon0 on the adapter, tunes it to the configured channel,
# then launches Wireshark on that interface.
#
# Configuration: edit the variables below to match your environment.
# IFACE     : physical Wi-Fi interface name of the sniffer adapter ("auto" to detect wlx* automatically)
# MON_IFACE : name for the monitor virtual interface
# CHANNEL   : Wi-Fi channel to lock to (0 = skip, use FREQ_MHZ instead)
# FREQ_MHZ  : frequency in MHz (used when CHANNEL=0)

set -euo pipefail

IFACE="${IFACE:-auto}"
MON_IFACE="mon0"
CHANNEL=165
FREQ_MHZ=5825   # used only when CHANNEL=0

log() { echo "[$(date '+%Y-%m-%d %T')] $*"; }

# Map a channel number to its center frequency (MHz). Used as a fallback when
# 'iw ... set channel' fails, so the fallback always matches CHANNEL instead
# of a stale, unrelated frequency.
channel_to_freq() {
    local ch="$1"
    if   (( ch == 14 )); then echo 2484
    elif (( ch >= 1 && ch <= 13 )); then echo $(( 2407 + 5 * ch ))
    elif (( ch >= 36 && ch <= 177 )); then echo $(( 5000 + 5 * ch ))
    else return 1
    fi
}

# ── Auto-detect interface if set to "auto" ──────────────────────────────────
if [[ "${IFACE}" == "auto" || -z "${IFACE}" ]]; then
    matched_ifaces=()
    for dev in /sys/class/net/wlx*; do
        if [[ -d "${dev}" ]]; then
            matched_ifaces+=( "$(basename "${dev}")" )
        fi
    done
    if [[ ${#matched_ifaces[@]} -ge 1 ]]; then
        IFACE="${matched_ifaces[0]}"
        if [[ ${#matched_ifaces[@]} -gt 1 ]]; then
            log "NOTE: Multiple wlx adapters found (${matched_ifaces[*]}). Using ${IFACE}."
        fi
    fi
fi

# ── Guard: adapter must be present ──────────────────────────────────────────
if [[ "${IFACE}" == "auto" || -z "${IFACE}" ]] || ! ip link show "${IFACE}" &>/dev/null; then
    if [[ "${IFACE}" == "auto" || -z "${IFACE}" ]]; then
        log "ERROR: USB Wi-Fi adapter (wlx*) not found."
    else
        log "ERROR: Interface ${IFACE} not found."
    fi
    log "Unplug and re-plug the USB Wi-Fi adapter, then run this script again."
    exit 1
fi

log "Adapter ${IFACE} detected — setting up ${MON_IFACE}..."

# ── Stop NetworkManager from fighting over the radio ───────────────────────
# NM periodically re-scans/reconnects even "disconnected" devices it manages,
# which can retune the shared wiphy out from under mon0. Mark IFACE
# permanently unmanaged (persists across reboots) instead of relying on a
# one-off 'nmcli device set managed no', which resets whenever NM re-detects
# the device.
NM_CONF="/etc/NetworkManager/NetworkManager.conf"
IFACE_MAC="$(cat "/sys/class/net/${IFACE}/address" 2>/dev/null || true)"

if [[ -n "${IFACE_MAC}" ]] && command -v nmcli &>/dev/null; then
    if [[ ! -f "${NM_CONF}" ]] || ! grep -qi "${IFACE_MAC}" "${NM_CONF}"; then
        log "Telling NetworkManager to permanently ignore ${IFACE} (${IFACE_MAC})..."
        if [[ -f "${NM_CONF}" ]] && grep -q '^\[keyfile\]' "${NM_CONF}"; then
            if grep -q '^unmanaged-devices=' "${NM_CONF}"; then
                sed -i "/^unmanaged-devices=/ s/\$/;mac:${IFACE_MAC}/" "${NM_CONF}"
            else
                sed -i "/^\[keyfile\]/a unmanaged-devices=mac:${IFACE_MAC}" "${NM_CONF}"
            fi
        else
            printf '\n[keyfile]\nunmanaged-devices=mac:%s\n' "${IFACE_MAC}" >> "${NM_CONF}"
        fi
        nmcli general reload
    fi
    nmcli device set "${IFACE}" managed no 2>/dev/null || true
fi

# ── Tear down any previous monitor interface with the same name ───────────
if ip link show "${MON_IFACE}" &>/dev/null; then
    log "Removing existing ${MON_IFACE}..."
    ip link set "${MON_IFACE}" down || true
    iw dev "${MON_IFACE}" del       || true
fi

# ── Create monitor interface ─────────────────────────────────────────────
ip link set "${IFACE}" down
iw dev "${IFACE}" interface add "${MON_IFACE}" type monitor
ip link set "${MON_IFACE}" up

# ── Tune to channel / frequency ──────────────────────────────────────────
if [[ "${CHANNEL}" -ne 0 ]]; then
    log "Setting ${MON_IFACE} to channel ${CHANNEL}..."
    if ! iw dev "${MON_IFACE}" set channel "${CHANNEL}"; then
        if fallback_freq=$(channel_to_freq "${CHANNEL}"); then
            log "WARNING: 'set channel' failed — trying freq ${fallback_freq} MHz instead..."
            iw dev "${MON_IFACE}" set freq "${fallback_freq}" || log "WARNING: 'set freq' also failed — interface is up but channel is unset."
        else
            log "WARNING: 'set channel ${CHANNEL}' failed and no frequency mapping is available for it — interface is up but channel is unset."
        fi
    fi
elif [[ "${FREQ_MHZ}" -ne 0 ]]; then
    log "Setting ${MON_IFACE} to ${FREQ_MHZ} MHz..."
    iw dev "${MON_IFACE}" set freq "${FREQ_MHZ}" || log "WARNING: 'set freq' failed — interface is up but channel is unset."
fi

# ── Final status ─────────────────────────────────────────────────────────
log "Done. Current state:"
iw dev "${MON_IFACE}" info

# ── Launch Wireshark ─────────────────────────────────────────────────────
log "Launching Wireshark on ${MON_IFACE}..."
wireshark -i "${MON_IFACE}" -k &
