# Atom VPN

A complete, self-hosted **WireGuard VPN**: one-command VPS server, Android app,
and Windows app. Full-tunnel routing with correct NAT, DNS, and MTU settings,
so the classic **"connected but no internet"** problem does not happen.

Built by Atom Development. This repository is public and contains **no secrets**:
all keys are generated on your own VPS and never committed here.

## Architecture

```
Android app ─┐                                ┌─ NAT (MASQUERADE)
             ├─ WireGuard tunnel (UDP 51820) ─┤  IP forwarding ON
Windows app ─┘        10.66.66.0/24           └─ Internet (VPS public IP)
```

- Protocol: WireGuard (fast, modern, audited)
- Tunnel network: `10.66.66.0/24`, server `10.66.66.1`
- Client routing: `AllowedIPs = 0.0.0.0/0, ::/0` (full tunnel, IPv4 + IPv6)
- DNS pushed in client config: `1.1.1.1, 9.9.9.1`
- Client MTU: `1280` (safe on mobile/carrier networks, avoids black-hole MTU)
- `PersistentKeepalive = 25` (keeps NAT mappings alive on mobile networks)

## 1. Server — one-command install (Ubuntu/Debian VPS)

SSH into your VPS, then:

```bash
git clone https://github.com/mratom1/Atom-VPN.git
cd Atom-VPN/server
sudo bash install.sh phone
```

The installer:

1. Installs WireGuard, qrencode, iptables, UFW.
2. Generates server keys **on the server** (`/etc/wireguard/`, mode 700).
3. Enables IPv4/IPv6 forwarding permanently (`/etc/sysctl.d/99-atom-vpn.conf`).
4. Writes `wg0.conf` with `PostUp`/`PostDown` NAT + forwarding rules, so
   routing is installed every time the tunnel starts.
5. Opens UDP 51820 in UFW and enables the `wg-quick@wg0` systemd service.
6. Creates your first client (`phone`) and prints its `.conf` **and a QR code**.
7. Runs a self-test (interface, forwarding, NAT, firewall, DNS, HTTPS).

It is idempotent — re-running repairs settings and keeps existing keys/clients.

> **Cloud firewall warning:** if your VPS provider has its own firewall/security
> group (AWS, Oracle, GCP, Hetzner Cloud, etc.), also allow **UDP 51820 inbound**
> there. UFW alone is not enough on those providers.

> **Interface/port already in use?** If the server already runs another
> WireGuard project on `wg0`/UDP 51820, don't disturb it — install Atom VPN
> side-by-side on a different interface and port instead:
>
> ```bash
> sudo WG_IF=wg1 WG_PORT=51821 bash install.sh phone
> sudo WG_IF=wg1 WG_PORT=51821 bash add-client.sh windows
> sudo WG_IF=wg1 WG_PORT=51821 bash self-test.sh
> ```
>
> (Allow UDP 51821 in the cloud firewall in that case.)

### Add more devices

```bash
sudo bash add-client.sh laptop
sudo bash add-client.sh tablet
```

Each device gets its own key pair and `10.66.66.x` address, its own `.conf`
in `/etc/wireguard/clients/`, and a QR code in the terminal.

### Check the server any time

```bash
sudo bash self-test.sh
sudo wg show
```

## 2. Android app

Download the APK from GitHub Actions artifacts (or a Release), install it,
then either:

- **Import .conf file** — pick the `.conf` from your server, or
- **Paste configuration** — paste the text the installer printed.

Tap **Connect**, accept the Android VPN permission dialog, done.
The app uses the official WireGuard tunnel library (`GoBackend`), shows
connection status and live download/upload totals, and stores your config
only in app-private storage.

## 3. Windows app

1. Install **WireGuard for Windows** first (free, official):
   https://www.wireguard.com/install/
   Atom VPN uses its tunnel-service mechanism (`wireguard.exe /installtunnelservice`).
2. Download `AtomVPN.exe` from GitHub Actions artifacts (or a Release).
3. Run it (it asks for administrator permission — required to install the
   tunnel service), **Import .conf file…**, then **Connect**.
4. Verify: open https://api.ipify.org — it should show your VPS IP.

Disconnect uninstalls the tunnel service; nothing keeps running in the background.

## Builds (GitHub Actions)

| Workflow | Trigger | Artifact |
|---|---|---|
| `.github/workflows/android.yml` | push to `android/**`, manual | `app-debug.apk` |
| `.github/workflows/windows.yml` | push to `windows/**`, manual | `AtomVPN.exe` (single file) |
| `.github/workflows/release.yml` | tag `v*` | GitHub Release with APK + EXE |

To make a release: `git tag v1.0.0 && git push origin v1.0.0`.

### Signing (optional)

The APK is a debug build (installable directly). For a signed release build,
create a keystore, store it base64-encoded in GitHub Actions secrets
(`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`), decode it
in the workflow, and add a `signingConfigs` block reading those env vars.
Never commit a keystore or passwords to this public repo.

## Troubleshooting: "connected but no internet"

Check in this order — the installer already handles 1–4, so start at 5 if you
used it:

1. **IP forwarding off** on server → `sysctl net.ipv4.ip_forward` must be `1`.
2. **NAT missing** → `sudo iptables -t nat -S POSTROUTING` must show a
   `MASQUERADE` rule for `10.66.66.0/24`.
3. **Forwarding blocked** → `sudo iptables -S FORWARD` must accept `wg0`;
   UFW `DEFAULT_FORWARD_POLICY` should be `ACCEPT`.
4. **Client config wrong** → `AllowedIPs = 0.0.0.0/0, ::/0`, `DNS = 1.1.1.1, 9.9.9.1`,
   `Endpoint = <VPS-IP>:51820`, `PersistentKeepalive = 25`.
5. **Cloud firewall** → allow **UDP 51820 inbound** in your VPS provider panel.
   Symptom: `sudo wg show` shows *no handshake* for your peer.
6. **Handshake OK but pages don't load** → MTU black hole. Client config already
   sets `MTU = 1280`; if you edited it, put it back.
7. **DNS only broken** (IP sites work, names don't) → make sure the client
   config still has the `DNS =` line; reconnect after changing it.
8. **Wrong endpoint IP** after VPS IP change → re-run `sudo bash add-client.sh <name>`
   after deleting the old client files, or edit `Endpoint` in the app config.

Run `sudo bash server/self-test.sh` on the VPS — it checks every layer above
and prints `FAIL` next to the broken one.

## Security notes

- Keys are generated on your VPS / device only. This public repo contains
  no private keys, no client configs, and no server addresses.
- `.gitignore` blocks `*.key`, `*.conf`, and keystores as a safety net.
- Each device has its own key pair; remove a device by deleting its peer
  block from `/etc/wireguard/wg0.conf`, its files in `/etc/wireguard/clients/`,
  then `sudo systemctl restart wg-quick@wg0`.
- Keep the VPS updated: `sudo apt update && sudo apt upgrade`.

## License

MIT — see `LICENSE`. WireGuard is a registered trademark of Jason A. Donenfeld;
this project is not affiliated with the WireGuard project.
