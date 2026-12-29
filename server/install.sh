#!/usr/bin/env bash
# Atom VPN — WireGuard server installer for Ubuntu/Debian VPS.
# One command:  sudo bash install.sh [client-name]
# Idempotent: re-running keeps existing keys/configs and only repairs settings.
set -euo pipefail

WG_DIR=/etc/wireguard
WG_IF="${WG_IF:-wg0}"
WG_PORT="${WG_PORT:-51820}"
WG_NET="10.66.66.0/24"
SERVER_IP="10.66.66.1"
DNS_SERVERS="1.1.1.1, 9.9.9.1"
CLIENT_NAME="${1:-phone}"
CLIENT_DIR="$WG_DIR/clients"

log() { echo "[atom-vpn] $*"; }
die() { echo "[atom-vpn] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash install.sh"
command -v apt-get >/dev/null || die "This installer supports Ubuntu/Debian (apt) only."

# --- Packages ---------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y wireguard wireguard-tools qrencode iptables iproute2 curl ufw

# --- Keys (generated ON the server, never leave it except client configs) ---
umask 077
mkdir -p "$WG_DIR" "$CLIENT_DIR"
chmod 700 "$WG_DIR" "$CLIENT_DIR"
if [ ! -f "$WG_DIR/server_private.key" ]; then
  wg genkey | tee "$WG_DIR/server_private.key" | wg pubkey > "$WG_DIR/server_public.key"
  log "Generated server keys."
else
  log "Server keys already exist — keeping them."
fi
SERVER_PRIVATE_KEY="$(cat "$WG_DIR/server_private.key")"
SERVER_PUBLIC_KEY="$(cat "$WG_DIR/server_public.key")"

# --- Public interface + public IP -------------------------------------------
PUBLIC_IF="$(ip -4 route show default | awk '{print $5; exit}')"
[ -n "$PUBLIC_IF" ] || die "No default IPv4 route found."
PUBLIC_IP="${PUBLIC_IP:-$(curl -fsS4 --max-time 10 https://api.ipify.org || true)}"
[ -n "$PUBLIC_IP" ] || die "Could not detect public IPv4. Re-run with PUBLIC_IP=<your.vps.ip> sudo -E bash install.sh"
log "Public interface: $PUBLIC_IF  Public IP: $PUBLIC_IP"

# --- IP forwarding (the #1 cause of 'connected but no internet') ------------
cat > /etc/sysctl.d/99-atom-vpn.conf <<'EOF'
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
sysctl -p /etc/sysctl.d/99-atom-vpn.conf >/dev/null
[ "$(sysctl -n net.ipv4.ip_forward)" = "1" ] || die "IPv4 forwarding could not be enabled."

# --- Server config ------------------------------------------------------------
# PostUp/PostDown install NAT masquerade + forwarding rules every time wg0
# starts, and remove them on stop, so routing can never silently go missing.
cat > "$WG_DIR/$WG_IF.conf" <<EOF
[Interface]
Address = $SERVER_IP/24
ListenPort = $WG_PORT
PrivateKey = $SERVER_PRIVATE_KEY
PostUp = iptables -t nat -C POSTROUTING -s $WG_NET -o $PUBLIC_IF -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $WG_NET -o $PUBLIC_IF -j MASQUERADE
PostUp = iptables -C FORWARD -i $WG_IF -j ACCEPT 2>/dev/null || iptables -A FORWARD -i $WG_IF -j ACCEPT
PostUp = iptables -C FORWARD -o $WG_IF -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -o $WG_IF -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
PostDown = iptables -t nat -D POSTROUTING -s $WG_NET -o $PUBLIC_IF -j MASQUERADE 2>/dev/null || true
PostDown = iptables -D FORWARD -i $WG_IF -j ACCEPT 2>/dev/null || true
PostDown = iptables -D FORWARD -o $WG_IF -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true
EOF
chmod 600 "$WG_DIR/$WG_IF.conf"

# Re-add peers for clients created by earlier runs / add-client.sh
for pub in "$CLIENT_DIR"/*.public.key; do
  [ -e "$pub" ] || continue
  name="$(basename "$pub" .public.key)"
  addr_file="$CLIENT_DIR/$name.address"
  [ -f "$addr_file" ] || continue
  cat >> "$WG_DIR/$WG_IF.conf" <<EOF

# client: $name
[Peer]
PublicKey = $(cat "$pub")
AllowedIPs = $(cat "$addr_file")/32
EOF
done

# --- Firewall -----------------------------------------------------------------
ufw allow "$WG_PORT/udp" >/dev/null
ufw allow OpenSSH >/dev/null 2>&1 || ufw allow 22/tcp >/dev/null
# Allow forwarding through UFW's policy as well (belt and braces with iptables)
if grep -q '^DEFAULT_FORWARD_POLICY=' /etc/default/ufw; then
  sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' /etc/default/ufw
fi
ufw --force enable >/dev/null || log "UFW enable skipped (check manually: ufw status)"

# --- Start / restart tunnel -----------------------------------------------------
systemctl enable "wg-quick@$WG_IF" >/dev/null
if systemctl is-active --quiet "wg-quick@$WG_IF"; then
  wg-quick down "$WG_IF" || true
fi
wg-quick up "$WG_IF"
log "WireGuard interface $WG_IF is up on UDP $WG_PORT."

# --- First client ---------------------------------------------------------------
bash "$(dirname "$0")/add-client.sh" "$CLIENT_NAME" || \
  bash "$WG_DIR/add-client.sh" "$CLIENT_NAME" || \
  log "Run add-client.sh to create a client config."

# --- Self-test --------------------------------------------------------------------
bash "$(dirname "$0")/self-test.sh" || true

cat <<EOF

============================================================
 Atom VPN server is ready.
 Endpoint : $PUBLIC_IP:$WG_PORT (UDP)
 Client   : $CLIENT_DIR/$CLIENT_NAME.conf  (also shown as QR above)
 Add more : sudo bash add-client.sh <name>   e.g. laptop, tablet
 Test     : sudo bash self-test.sh
============================================================
EOF
