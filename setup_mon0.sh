#!/usr/bin/env bash
# setup_mon0.sh — Set up a Wi-Fi monitor interface & configure sniffer VM.
#
# Usage:
#   sudo ./setup_mon0.sh                  # Run setup. Auto-installs everything if first run on a new VM,
#                                         # otherwise configures mon0 immediately.
#   sudo ./setup_mon0.sh -c 36            # Setup mon0 on channel 36
#   sudo ./setup_mon0.sh --gui            # Setup mon0 and launch local Wireshark GUI
#   sudo ./setup_mon0.sh -w 15            # Wait up to 15s for USB adapter (boot service)
#   sudo ./setup_mon0.sh --install        # Force full re-installation / update of VM setup
#
# Configuration: edit the variables below or pass command-line arguments.
# IFACE            : physical Wi-Fi interface name ("auto" to detect wlx* automatically)
# MON_IFACE        : name for the monitor virtual interface
# CHANNEL          : Wi-Fi channel to lock to (0 = use FREQ_MHZ)
# FREQ_MHZ         : frequency in MHz (used when CHANNEL=0)
# LAUNCH_WIRESHARK : true to open local Wireshark GUI, false for headless/remote capture
# WAIT_SECS        : seconds to wait for USB adapter to appear before failing

set -euo pipefail

SCRIPT_PATH="$(readlink -f "$0" 2>/dev/null || realpath "$0" 2>/dev/null || echo "$0")"
IFACE="${IFACE:-auto}"
MON_IFACE="mon0"
CHANNEL=165
FREQ_MHZ=5825   # used only when CHANNEL=0
LAUNCH_WIRESHARK="${LAUNCH_WIRESHARK:-false}"
WAIT_SECS="${WAIT_SECS:-0}"
FORCE_INSTALL=false

log() { echo "[$(date '+%Y-%m-%d %T')] $*"; }

# ── Parse command-line arguments ─────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        -I|--install)
            FORCE_INSTALL=true
            shift
            ;;
        -g|--gui)
            LAUNCH_WIRESHARK=true
            shift
            ;;
        --no-gui)
            LAUNCH_WIRESHARK=false
            shift
            ;;
        -c|--channel)
            CHANNEL="$2"
            shift 2
            ;;
        -f|--freq)
            FREQ_MHZ="$2"
            CHANNEL=0
            shift 2
            ;;
        -i|--interface)
            IFACE="$2"
            shift 2
            ;;
        -m|--mon-interface)
            MON_IFACE="$2"
            shift 2
            ;;
        -w|--wait)
            WAIT_SECS="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: sudo $0 [options]"
            echo ""
            echo "Options:"
            echo "  (no args)                Auto-configures mon0 (auto-installs if first run on new VM)"
            echo "  --info                   Display macOS Wireshark connection guide (CLI & GUI)"
            echo "  -I, --install            Force full re-installation (packages, mDNS, boot service, sudoers)"
            echo "  -g, --gui                Launch Wireshark GUI after setting up monitor interface"
            echo "      --no-gui             Do not launch Wireshark GUI (default)"
            echo "  -c, --channel <num>      Wi-Fi channel (default: 165, 0 = use frequency)"
            echo "  -f, --freq <MHz>         Frequency in MHz (default: 5825)"
            echo "  -i, --interface <name>   Physical interface (default: auto)"
            echo "  -m, --mon-interface <name> Monitor interface name (default: mon0)"
            echo "  -w, --wait <secs>        Seconds to wait for USB adapter (default: 0)"
            echo "  -h, --help               Show this help message"
            exit 0
            ;;
        --info)
            if [[ -x /usr/local/bin/sniffer-info ]]; then
                /usr/local/bin/sniffer-info
            else
                echo "Sniffer Hostname : sniffer.local"
                echo "Monitor Interface: mon0"
                echo ""
                echo "Run in macOS Terminal:"
                echo "  ssh -4 ${SUDO_USER:-user}@sniffer.local \"sudo dumpcap -i mon0 -P -w -\" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -"
            fi
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

# ── Root check ───────────────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: This script must be run as root (use sudo)." >&2
    exit 1
fi

# ── Auto-Detect if New VM Installation is Required ────────────────────────────
AUTO_INSTALL=false
if [[ "${FORCE_INSTALL}" == "true" ]]; then
    AUTO_INSTALL=true
elif [[ ! -f /etc/systemd/system/setup-mon0.service ]] || \
     [[ ! -f /etc/sudoers.d/capture-nopasswd ]] || \
     [[ ! -f /usr/local/bin/setup_mon0.sh ]] || \
     [[ ! -f /usr/local/bin/sniffer-desktop-notify.sh ]] || \
     [[ ! -f /usr/local/bin/sniffer-info ]] || \
     [[ ! -f /etc/profile.d/sniffer-motd.sh ]] || \
     ! command -v avahi-daemon &>/dev/null; then
    AUTO_INSTALL=true
fi

# ── VM Installation Routine ──────────────────────────────────────────────────
if [[ "${AUTO_INSTALL}" == "true" ]]; then
    log "================================================================"
    log "Detected first-time setup — configuring Sniffer VM..."
    log "================================================================"

    # 1. Install necessary system packages
    log "[1/5] Installing required packages (openssh-server, avahi-daemon, iw, tcpdump, tshark, zenity, libnotify-bin)..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    echo "wireshark-common wireshark-common/install-setuid boolean true" | debconf-set-selections 2>/dev/null || true
    apt-get install -y -qq openssh-server avahi-daemon avahi-utils iw tcpdump tshark zenity libnotify-bin >/dev/null

    # 2. Configure Hostname & mDNS (sniffer.local)
    log "[2/5] Configuring hostname 'sniffer' & mDNS (sniffer.local)..."
    hostnamectl set-hostname sniffer
    if grep -q '^127.0.1.1' /etc/hosts; then
        sed -i 's/^127.0.1.1.*/127.0.1.1\tsniffer/' /etc/hosts
    else
        printf '\n127.0.1.1\tsniffer\n' >> /etc/hosts
    fi
    systemctl enable --now ssh avahi-daemon >/dev/null 2>&1 || true

    # Open firewall ports if ufw is active
    if command -v ufw &>/dev/null && ufw status | grep -qw "active"; then
        log "Configuring ufw firewall rules..."
        ufw allow 22/tcp >/dev/null 2>&1 || true
        ufw allow 5353/udp >/dev/null 2>&1 || true
    fi

    # 3. Configure passwordless sudo for capture commands
    TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "")}"
    if [[ -z "${TARGET_USER}" || "${TARGET_USER}" == "root" ]]; then
        # Fallback to first normal user with UID >= 1000
        TARGET_USER="$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd |cd user1cd | echo "")"
    fi

    if [[ -n "${TARGET_USER}" && "${TARGET_USER}" != "root" ]]; then
        log "[3/5] Granting passwordless capture permissions to user '${TARGET_USER}'..."
        cat <<EOF > /etc/sudoers.d/capture-nopasswd
${TARGET_USER} ALL=(ALL) NOPASSWD: /usr/bin/dumpcap, /usr/sbin/dumpcap, /usr/bin/tcpdump, /usr/sbin/tcpdump, /usr/local/bin/setup_mon0.sh
EOF
        chmod 0440 /etc/sudoers.d/capture-nopasswd
    else
        log "[3/5] Target user not found; skipping sudoers user-specific config."
    fi

    # 4. Install script to /usr/local/bin/
    log "[4/5] Installing setup_mon0.sh to /usr/local/bin/setup_mon0.sh..."
    cp "${SCRIPT_PATH}" /usr/local/bin/setup_mon0.sh
    chmod +x /usr/local/bin/setup_mon0.sh

    # 5. Create and enable systemd service for boot auto-start
    log "[5/5] Configuring reminders & boot service..."
    cat <<EOF > /etc/systemd/system/setup-mon0.service
[Unit]
Description=Set up Wi-Fi Monitor Interface mon0 at Boot
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/setup_mon0.sh --wait 15
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable setup-mon0.service >/dev/null 2>&1

    # Configure Terminal / SSH login banner reminder
    cat <<'EOF' > /etc/profile.d/sniffer-motd.sh
# Sniffer status banner on login / shell open
if [[ -t 1 ]]; then
    if ip link show mon0 &>/dev/null && iw dev mon0 info &>/dev/null; then
        ch="$(iw dev mon0 info 2>/dev/null | grep -o 'channel [0-9]*' || echo 'active')"
        echo -e "\033[1;32m================================================================\033[0m"
        echo -e "\033[1;32m 📡 Wi-Fi Sniffer is READY\033[0m (mon0, ${ch}, sniffer.local)"
        echo -e " To capture live on macOS, run in Mac Terminal:"
        echo -e "   \033[1;36mssh -4 ${USER}@sniffer.local \"sudo dumpcap -i mon0 -P -w -\" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -\033[0m"
        echo -e "   \033[1m(or run shortcut: sniff 165)\033[0m"
        echo -e "\033[1;32m================================================================\033[0m"
    else
        echo -e "\033[1;33m================================================================\033[0m"
        echo -e "\033[1;31m ⚠️  Wi-Fi Sniffer: USB adapter is NOT connected!\033[0m"
        echo -e " In VMware Fusion top menu:"
        echo -e "   \033[1;33mVirtual Machine ➔ USB & Bluetooth ➔ Check your Wi-Fi adapter\033[0m"
        echo -e " Tip: In VM Settings, set 'Plug In Action' to 'Connect to Linux'."
        echo -e " Then run: \033[1msudo setup_mon0.sh\033[0m"
        echo -e "\033[1;33m================================================================\033[0m"
    fi
fi
EOF
    chmod +x /etc/profile.d/sniffer-motd.sh

    # Ensure /etc/bash.bashrc sources it so EVERY local GUI terminal window shows it too
    if ! grep -q 'sniffer-motd.sh' /etc/bash.bashrc 2>/dev/null; then
        printf '\n[ -f /etc/profile.d/sniffer-motd.sh ] && . /etc/profile.d/sniffer-motd.sh\n' >> /etc/bash.bashrc
    fi

    # Configure Desktop GUI login notification / popup
    cat <<'EOF' > /usr/local/bin/sniffer-desktop-notify.sh
#!/usr/bin/env bash
# Runs on desktop login (or manually) to display sniffer status window
if [[ "${1:-}" != "--now" ]]; then
    sleep 2
fi

# Wait up to 5s if mon0 is still initializing from boot service
for i in {1..5}; do
    if ip link show mon0 &>/dev/null && iw dev mon0 info &>/dev/null; then
        break
    fi
    sleep 1
done

if ip link show mon0 &>/dev/null && iw dev mon0 info &>/dev/null; then
    # Sniffer is ready: pop up the Mac Host Connection Guide window
    if [[ -x /usr/local/bin/sniffer-info ]]; then
        /usr/local/bin/sniffer-info
    fi
else
    # USB adapter not connected: pop up the USB Disconnect Warning window
    if command -v zenity &>/dev/null; then
        zenity --warning --title="Wi-Fi Sniffer: USB Not Connected" \
            --text="<big><b>⚠️ USB Wi-Fi Adapter Not Connected</b></big>\n\nThe Wi-Fi dongle is not attached to this Ubuntu VM.\n\n<b>How to fix in VMware Fusion:</b>\n1. Top Menu: <b>Virtual Machine ➔ USB & Bluetooth ➔ Check Wi-Fi Adapter</b>\n2. (Recommended) <b>Virtual Machine ➔ Settings ➔ USB & Bluetooth ➔ Set 'Connect to Linux'</b>" \
            --width=460 2>/dev/null &
    elif command -v notify-send &>/dev/null; then
        notify-send -u critical -i dialog-warning "Wi-Fi Sniffer: USB Not Connected" "Please attach USB Wi-Fi dongle via VMware Fusion menu:\nVirtual Machine -> USB & Bluetooth"
    fi
fi
EOF
    chmod +x /usr/local/bin/sniffer-desktop-notify.sh

    # Configure sniffer-info helper command
    cat <<'EOF' > /usr/local/bin/sniffer-info
#!/usr/bin/env bash
# sniffer-info — Display macOS Host connection guide in terminal or GUI window

TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || whoami 2>/dev/null || echo "user")}"
if [[ "${TARGET_USER}" == "root" ]]; then
    TARGET_USER="$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd || echo "user")"
fi
CH="$(iw dev mon0 info 2>/dev/null | grep -o 'channel [0-9]*' | awk '{print $2}' || echo "165")"

if [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]] && command -v zenity &>/dev/null; then
    zenity --info --title="Wi-Fi Sniffer — macOS Host Setup Guide" \
        --text="<big><b>📡 Wi-Fi Sniffer is READY (Channel ${CH})</b></big>\n\n<b>Hostname:</b> sniffer.local\n<b>Interface:</b> mon0\n\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n<b><u>HOW TO CAPTURE FROM MAC HOST:</u></b>\n\n<b>1. Live Stream in Mac Terminal:</b>\n<tt>ssh -4 ${TARGET_USER}@sniffer.local \"sudo dumpcap -i mon0 -P -w -\" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -</tt>\n\n<b>2. Terminal Shortcut (in ~/.zshrc on Mac):</b>\n<tt>sniff ${CH}</tt>\n\n<b>3. Wireshark GUI Extcap (sshdump):</b>\nServer: <b>sniffer.local</b> | User: <b>${TARGET_USER}</b> | Interface: <b>mon0</b> | Check: <b>Use sudo</b>\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" \
        --width=580 2>/dev/null &
fi

echo ""
echo "================================================================"
echo " 📡 Wi-Fi Sniffer Status: READY (mon0, Channel ${CH})"
echo "================================================================"
echo " Hostname : sniffer.local"
echo " Interface: mon0"
echo ""
echo " 💻 HOW TO USE ON MAC HOST:"
echo ""
echo " 1. Live Capture (Run in macOS Terminal):"
echo "    ssh -4 ${TARGET_USER}@sniffer.local \"sudo dumpcap -i mon0 -P -w -\" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -"
echo ""
echo " 2. macOS Shortcut (Add to ~/.zshrc on Mac):"
echo "    sniff ${CH}"
echo ""
echo " 3. Wireshark GUI Extcap (sshdump / wifidump):"
echo "    • Server: sniffer.local"
echo "    • User: ${TARGET_USER}"
echo "    • Interface: mon0"
echo "    • Check: 'Use sudo on the remote machine'"
echo "================================================================"
EOF
    chmod +x /usr/local/bin/sniffer-info

    # Create Desktop Launcher
    mkdir -p /usr/share/applications
    cat <<'EOF' > /usr/share/applications/sniffer-info.desktop
[Desktop Entry]
Type=Application
Name=Wi-Fi Sniffer Mac Guide
Comment=Show Wireshark Mac Host Connection Guide
Exec=/usr/local/bin/sniffer-info
Icon=network-wireless
Terminal=false
Categories=Network;Utility;
EOF

    # Copy launcher to user's Desktop if available
    USER_HOME="$(eval echo "~${TARGET_USER}" 2>/dev/null || echo "")"
    if [[ -n "${USER_HOME}" && -d "${USER_HOME}/Desktop" ]]; then
        cp /usr/share/applications/sniffer-info.desktop "${USER_HOME}/Desktop/" 2>/dev/null || true
        chmod +x "${USER_HOME}/Desktop/sniffer-info.desktop" 2>/dev/null || true
        chown "${TARGET_USER}:${TARGET_USER}" "${USER_HOME}/Desktop/sniffer-info.desktop" 2>/dev/null || true
    fi

    mkdir -p /etc/xdg/autostart
    cat <<'EOF' > /etc/xdg/autostart/sniffer-notify.desktop
[Desktop Entry]
Type=Application
Name=Wi-Fi Sniffer Notifier
Exec=/usr/local/bin/sniffer-desktop-notify.sh
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
EOF

    log "VM configuration complete! Proceeding with interface setup..."
    log "----------------------------------------------------------------"
fi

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

# ── Helper to find physical interface ────────────────────────────────────────
find_interface() {
    if [[ "${IFACE}" == "auto" || -z "${IFACE}" ]]; then
        local matched_ifaces=()
        for dev in /sys/class/net/wlx*; do
            if [[ -d "${dev}" ]]; then
                matched_ifaces+=( "$(basename "${dev}")" )
            fi
        done
        if [[ ${#matched_ifaces[@]} -ge 1 ]]; then
            DETECTED_IFACE="${matched_ifaces[0]}"
            if [[ ${#matched_ifaces[@]} -gt 1 ]]; then
                log "NOTE: Multiple wlx adapters found (${matched_ifaces[*]}). Using ${DETECTED_IFACE}."
            fi
            return 0
        fi
        return 1
    else
        if ip link show "${IFACE}" &>/dev/null; then
            DETECTED_IFACE="${IFACE}"
            return 0
        fi
        return 1
    fi
}

# ── Detect interface (with optional wait loop for boot/hotplug) ─────────────
DETECTED_IFACE=""
if ! find_interface; then
    if (( WAIT_SECS > 0 )); then
        log "Waiting up to ${WAIT_SECS}s for USB Wi-Fi adapter..."
        for (( i=1; i<=WAIT_SECS; i++ )); do
            sleep 1
            if find_interface; then
                log "Adapter detected after ${i}s."
                break
            fi
        done
    fi
fi

if [[ -z "${DETECTED_IFACE}" ]]; then
    echo "" >&2
    log "================================================================" >&2
    log "ERROR: USB Wi-Fi adapter not found in Ubuntu VM!" >&2
    log "================================================================" >&2
    
    # Check if any wireless/USB devices show up in lsusb
    if command -v lsusb &>/dev/null; then
        usb_devs="$(lsusb 2>/dev/null || true)"
        if [[ -n "${usb_devs}" ]]; then
            log "Connected USB devices in VM:" >&2
            echo "${usb_devs}" | while read -r line; do echo "  * $line" >&2; done
        fi
    fi

    echo "" >&2
    log "Reminders to fix this in VMware Fusion / Hypervisor:" >&2
    log "1. Pass USB dongle to VM:" >&2
    log "   In VMware Fusion top menu: Virtual Machine -> USB & Bluetooth -> Check your Wi-Fi adapter." >&2
    log "2. Set Auto-Connect on Boot (Permanent Fix):" >&2
    log "   Virtual Machine -> Settings... -> USB & Bluetooth -> Select your Wi-Fi dongle -> set 'Plug In Action' to 'Connect to Linux'." >&2
    log "3. If already checked, unplug and re-plug the USB adapter." >&2
    log "================================================================" >&2

    # If running with a GUI display active, also pop up a visual warning window
    if [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]] && command -v zenity &>/dev/null; then
        zenity --warning --title="Wi-Fi Sniffer: USB Not Connected" \
            --text="<big><b>⚠️ USB Wi-Fi Adapter Not Connected</b></big>\n\nThe Wi-Fi dongle is not attached to this Ubuntu VM.\n\n<b>How to fix in VMware Fusion:</b>\n1. Top Menu: <b>Virtual Machine ➔ USB & Bluetooth ➔ Check Wi-Fi Adapter</b>\n2. <b>Virtual Machine ➔ Settings ➔ USB & Bluetooth ➔ Set 'Connect to Linux'</b>" \
            --width=450 2>/dev/null &
    fi
    exit 1
fi
IFACE="${DETECTED_IFACE}"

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
        nmcli general reload 2>/dev/null || true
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

# ── Optional: Launch local Wireshark ─────────────────────────────────────
if [[ "${LAUNCH_WIRESHARK}" == "true" ]]; then
    if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
        log "WARNING: No display detected (DISPLAY/WAYLAND_DISPLAY unset). Skipping Wireshark GUI launch."
    elif ! command -v wireshark &>/dev/null; then
        log "WARNING: wireshark command not found. Skipping GUI launch."
    else
        log "Launching Wireshark on ${MON_IFACE}..."
        wireshark -i "${MON_IFACE}" -k &
    fi
else
    log "Monitor interface ${MON_IFACE} is ready."
fi

# Trigger desktop notification if desktop environment is active
if [[ -x /usr/local/bin/sniffer-desktop-notify.sh ]]; then
    /usr/local/bin/sniffer-desktop-notify.sh --now 2>/dev/null &
fi

TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "user")}"
if [[ "${TARGET_USER}" == "root" ]]; then
    TARGET_USER="$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd || echo "user")"
fi

echo ""
echo "================================================================"
echo " 📡 Wi-Fi Sniffer is READY on Channel ${CHANNEL} (${MON_IFACE})"
echo "================================================================"
echo " Hostname : sniffer.local"
echo " Interface: ${MON_IFACE}"
echo ""
echo " 💻 HOW TO USE ON MAC HOST:"
echo ""
echo " 1. Live Capture (Run in macOS Terminal):"
echo "    ssh -4 ${TARGET_USER}@sniffer.local \"sudo dumpcap -i ${MON_IFACE} -P -w -\" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -"
echo ""
echo " 2. macOS Zsh Shortcut (Add to ~/.zshrc on Mac):"
echo "    sniff ${CHANNEL}"
echo ""
echo " 3. Wireshark GUI Extcap (sshdump / wifidump):"
echo "    • Server: sniffer.local"
echo "    • User: ${TARGET_USER}"
echo "    • Interface: ${MON_IFACE}"
echo "    • Check: 'Use sudo on the remote machine'"
echo "================================================================"
