# macOS + Ubuntu Wi-Fi Sniffer Setup & Remote Wireshark Capture

A complete guide and automation toolkit for using an **Ubuntu Linux VM** (VMware Fusion / UTM / Parallels) as a dedicated Wi-Fi sniffer and streaming raw 802.11 monitor-mode captures in real time directly to **native Wireshark on macOS**.

---

## 1. Why macOS Host + Ubuntu VM Architecture?

* **macOS Wi-Fi Limitation:** macOS does not allow third-party USB Wi-Fi dongles to enter raw 802.11 monitor mode with Radiotap packet headers (MCS index, RSSI, A-MPDU, channel width).
* **Linux Kernel Support:** Modern Linux has in-kernel drivers for USB Wi-Fi 6/6E/7 adapters (such as Netgear A9000, MediaTek, Realtek).
* **Native macOS Analysis:** Running Wireshark directly on macOS provides native Retina UI rendering, shortcuts, fast filtering, and eliminates X11/VNC display lag.
* **Multi-Gigabit Virtual Pipe:** Under VMware Fusion / UTM NAT networking, packet streaming between Ubuntu and macOS runs in-memory over the virtual hypervisor switch at **7+ Gbps** (over 25× the maximum Wi-Fi air capture throughput), ensuring **zero packet drops**.

```text
 ┌────────────────────────────────────────────────────────┐
 │                      macOS Host                        │
 │  ┌──────────────────────────────────────────────────┐  │
 │  │      Native Wireshark GUI (Retina / Smooth)      │  │
 │  └──────────────────────────▲───────────────────────┘  │
 │                             │ stdin pipe (pcapng stream)
 │                  ssh -4 ... │ (7+ Gbps Virtual NAT Link)
 └─────────────────────────────┼──────────────────────────┘
                               │
 ┌─────────────────────────────┼──────────────────────────┐
 │                      Ubuntu Linux VM                   │
 │  ┌──────────────────────────┴───────────────────────┐  │
 │  │        dumpcap / tcpdump (Headless capture)      │  │
 │  └──────────────────────────▲───────────────────────┘  │
 │                             │ mon0 (Monitor Mode)      │
 │  ┌──────────────────────────┴───────────────────────┐  │
 │  │    USB Wi-Fi Dongle (Netgear A9000 / MT7921au)   │  │
 │  └──────────────────────────────────────────────────┘  │
 └────────────────────────────────────────────────────────┘
```

---

## 2. Hardware & VM Preparation

### Supported Adapters
* **Recommended:** USB Wi-Fi 6/6E/7 adapters with in-kernel Linux driver support (e.g. Netgear A9000 / Mediatek / Realtek).
* Reference: [Linux In-Kernel Supported USB Wi-Fi Adapters](https://github.com/morrownr/USB-WiFi/blob/main/home/USB_WiFi_Adapters_that_are_supported_with_Linux_in-kernel_drivers.md#be6500---usb30---24-ghz-5-ghz-and-6-ghz-wifi-7)

### VM Hypervisor Settings (VMware Fusion)
1. **Connect USB Dongle:** In the top menu: `Virtual Machine` → `USB & Bluetooth` → Check your USB Wi-Fi adapter.
2. **Permanent Auto-Connect on Boot (Prevent Disconnects on Reboot):**
   * Open `Virtual Machine` → `Settings...` → `USB & Bluetooth`.
   * Click the arrow next to your USB Wi-Fi Adapter (or select it from the list).
   * Under **"Plug In Action"** (or "When this device is plugged in"), choose **"Connect to Linux"** (instead of "Ask what to do" or "Connect to Mac").
   * This forces VMware Fusion to automatically attach the USB Wi-Fi dongle to the Ubuntu VM whenever the VM boots up or the dongle is re-plugged.
3. **Network Adapter:** Set network mode to **NAT** (default). macOS will assign an IP to the VM on the virtual network.

---

## 3. Ubuntu VM Setup (Guest)

In a fresh or existing Ubuntu VM, clone/copy this repository and run:

```bash
sudo ./setup_mon0.sh
```

### What `setup_mon0.sh` does automatically:
1. **Dependency Installation:** Automatically installs `openssh-server`, `avahi-daemon`, `iw`, `tcpdump`, and `tshark` (which provides `dumpcap`).
2. **mDNS Resolution (`sniffer.local`):** Sets hostname to `sniffer` and starts `avahi-daemon` so macOS can reach the VM by name regardless of DHCP IP changes.
3. **Passwordless Capture:** Adds `/etc/sudoers.d/capture-nopasswd` so remote SSH packet streams never hang on password prompts.
4. **Permanent NetworkManager Unmanage:** Instructs NetworkManager to ignore the USB adapter's MAC address so the OS never silently retunes the channel.
5. **Systemd Boot Service (`setup-mon0.service`):** Configures `mon0` in monitor mode automatically on every VM reboot without opening local GUI windows.
6. **Automatic Status & Reminders:**
   * **Desktop Login:** Pops up a warning window (`zenity`) if the USB dongle is missing, or displays a desktop notification when `mon0` is ready.
   * **Terminal / SSH Login:** Prints a colorful banner on login with the current channel and exact Mac capture command.
   * **Mac Setup Guide (`sniffer-info`):** Run `sniffer-info` anytime in Ubuntu terminal or double-click the `Wi-Fi Sniffer Mac Guide` on desktop to open a GUI dialog with Mac connection commands.
7. **Initial Tuning:** Immediately creates `mon0` and tunes it to default **Channel 165** (5825 MHz).

---

## 4. macOS Host Setup (Mac)

Run these quick setup steps **once** on your Mac.

### Step 1: Install Wireshark
If not already installed:
```bash
brew install --cask wireshark
```

### Step 2: Configure SSH Key Authentication & Trust `sniffer.local`

```bash
# 1. Trust sniffer.local host key
ssh-keyscan -H sniffer.local >> ~/.ssh/known_hosts

# 2. Copy your Mac's SSH public key to the Ubuntu VM
ssh-copy-id <username>@sniffer.local
```
*(Replace `<username>` with your Ubuntu user, e.g. `charlie`)*.

### Step 3: Verify Connectivity

```bash
ping sniffer.local
ssh <username>@sniffer.local "echo SSH OK"
```

---

## 5. Live Capture from macOS

### Method A: Direct SSH Pipe to Native Wireshark (Recommended)

Run this single command in **macOS Terminal**:

```bash
ssh -4 <username>@sniffer.local "sudo dumpcap -i mon0 -P -w -" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -
```

#### Why this command works:
* `-4`: Forces IPv4 connection to prevent IPv6 link-local interface scope issues.
* `-P`: Preserves pcapng format headers and packet timestamps.
* `-w -`: Writes raw binary packet capture to standard output over SSH.
* `-k -i -`: Opens macOS native Wireshark capturing immediately from standard input.

#### Alternative using `tcpdump` with explicit Radiotap radio headers:
```bash
ssh -4 <username>@sniffer.local "sudo tcpdump -i mon0 -y IEEE802_11_RADIO -U -w -" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -
```

---

### Method B: Wireshark GUI Extcap (`sshdump` / `wifidump`)

If you prefer launching captures directly from the Wireshark GUI on macOS:

1. Open **Wireshark** on macOS.
2. Click the gear icon next to **SSH remote capture (`sshdump`)** or **Wi-Fi remote capture (`wifidump`)**.
3. Fill in the parameters:
   * **Server**: `sniffer.local` (or VM IP `172.16.x.x`)
   * **Port**: `22`
   * **Authentication**: Select your private key (e.g. `~/.ssh/id_ed25519` or `~/.ssh/id_rsa`)
   * **Capture Interface**: `mon0`
   * Check the box: **Use sudo on the remote machine**
4. Click **Start**.

---

### Method C: Create macOS Terminal Shortcut (Recommended)

Add this enhanced helper function to your `~/.zshrc` on macOS. It pre-checks that the Wi-Fi adapter is connected before launching Wireshark, providing an immediate reminder if the USB device is disconnected:

```bash
# Add to ~/.zshrc
sniff() {
    local ch="${1:-165}"
    local user="charlie"  # replace with your Ubuntu username
    
    echo "Checking sniffer and tuning to Channel $ch..."
    if ! ssh -4 "${user}@sniffer.local" "sudo /usr/local/bin/setup_mon0.sh -c $ch"; then
        echo "" >&2
        echo "❌ Sniffer setup failed! Check if USB Wi-Fi adapter is attached to the VM." >&2
        echo "   In VMware Fusion: Virtual Machine -> USB & Bluetooth -> Check your Wi-Fi adapter." >&2
        return 1
    fi
    
    echo "Starting Wireshark on macOS..."
    ssh -4 "${user}@sniffer.local" "sudo dumpcap -i mon0 -P -w -" | /Applications/Wireshark.app/Contents/MacOS/Wireshark -k -i -
}
```

Now you can capture any channel with a single command from your Mac:
```bash
sniff 36       # Checks adapter, tunes to Channel 36, and opens Wireshark
sniff 165      # Checks adapter, tunes to Channel 165, and opens Wireshark
```

---

## 6. Changing Channels & Frequencies

You can change channels remotely from macOS without logging into the VM:

```bash
# Method 1: Using setup_mon0.sh
ssh -4 <username>@sniffer.local "sudo setup_mon0.sh -c 36"

# Method 2: Direct iw command
ssh -4 <username>@sniffer.local "sudo iw dev mon0 set channel 36"

# Method 3: Set 5 GHz / 6 GHz channel with bandwidth (e.g. 80 MHz)
ssh -4 <username>@sniffer.local "sudo iw dev mon0 set channel 36 80MHz"
```

---

## 7. Decrypting WPA/WPA2/WPA3 Traffic in Wireshark

To view unencrypted payload data (DNS, TLS handshakes, HTTP, MQTT):

1. **Capture 4-Way Handshake:** Ensure a client disconnects and reconnects while capture is running. Filter by `eapol` to confirm the handshake is captured.
2. **Configure Wireshark Decryption:**
   * In macOS Wireshark, go to **Wireshark → Preferences → Protocols → IEEE 802.11**.
   * Check **Enable decryption**.
   * In **Decryption Keys**, click **+** and add:
     * **Key type**: `wpa-pwd`
     * **Key**: `password:SSID` (e.g. `SecretPassword123:Nordic_AP`)

---

## 8. Troubleshooting Guide

| Issue / Error | Root Cause | Solution |
| :--- | :--- | :--- |
| `USB Wi-Fi adapter not found in Ubuntu VM` | The USB dongle is connected to the Mac host instead of the VM after reboot. | In VMware Fusion: `Virtual Machine` → `USB & Bluetooth` → Check your adapter. Set `Plug In Action` to `Connect to Linux` in VM Settings for permanent auto-connect. |
| `sudo: A terminal is required to authenticate` | `sudo` on Ubuntu tried to prompt for a password during non-interactive SSH pipe. | Run `sudo ./setup_mon0.sh` on Ubuntu once to configure `/etc/sudoers.d/capture-nopasswd`. |
| `End of file on pipe magic during open.` | Wireshark received 0 bytes on stdin because remote SSH command failed immediately. | Run SSH command without Wireshark pipe (`ssh charlie@sniffer.local "sudo dumpcap -i mon0 -c 1"`) to see error. |
| `The authenticity of host 'sniffer.local' can't be established` | SSH host key prompt is blocking standard input in the pipe. | Run `ssh-keyscan -H sniffer.local >> ~/.ssh/known_hosts` on macOS. |
| Hostname resolves to `fe80::...%bridge101` and hangs | macOS mDNS attempted IPv6 link-local routing. | Always add the **`-4`** flag (`ssh -4 ...`) when connecting to `sniffer.local`. |
| Channel changes back to old channel automatically | NetworkManager periodically scans and retunes radio. | Handled automatically by `setup_mon0.sh` via `NetworkManager.conf` unmanaged MAC entries. |
