#!/usr/bin/env bash
# Atom VPN — add a client device. Usage: sudo bash add-client.sh <name>
# Creates /etc/wireguard/clients/<name>.conf + QR code. Re-running with the
# same name just re-prints the existing config (keys are never rotated silently).
set -euo pipefail

WG_DIR=/etc/wireguard
WG_IF="${WG_IF:-wg0}"
WG_PORT="${WG_PORT:-51820}"
CLIENT_DIR="$WG_DIR/clients"
NAME="${1:?Usage: sudo bash add-client.sh <name>}"
NAME="$(echo "$NAME" | tr -cd 'a-zA-Z0-9_-')"
[ -n "$NAME" ] || { echo "Invalid client name" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash add-client.sh $NAME" >&2; exit 1; }
[ -f "$WG_DIR/server_public.key" ] || { echo "Server not installed yet — run install.sh first." >&2; exit 1; }

umask 077
mkdir -p "$CLIENT_DIR"

if [ -f "$CLIENT_DIR/$NAME.conf" ]; then
  echo "[atom-vpn] Client '$NAME' already exists — showing existing config."
else
  # Pick the next free 10.66.66.x address (.2 - .254)
  used="$(cat "$CLIENT_DIR"/*.address 2>/dev/null || true)"
  addr=""
  for i in $(seq 2 254); do
    if ! echo "$used" | grep -qx "10.66.66.$i"; then addr="10.66.66.$i"; break; fi
  done
  [ -n "$addr" ] || { echo "No free client addresses left." >&2; exit 1; }

  wg genkey | tee "$CLIENT_DIR/$NAME.private.key" | wg pubkey > "$CLIENT_DIR/$NAME.public.key"
  echo "$addr" > "$CLIENT_DIR/$NAME.address"

  PUBLIC_IP="${PUBLIC_IP:-$(curl -fsS4 --max-time 10 https://api.ipify.org)}"
  cat > "$CLIENT_DIR/$NAME.conf" <<EOF
[Interface]
PrivateKey = $(cat "$CLIENT_DIR/$NAME.private.key")
Address = $addr/32
DNS = 1.1.1.1, 9.9.9.1
MTU = 1280

[Peer]
PublicKey = $(cat "$WG_DIR/server_public.key")
Endpoint = $PUBLIC_IP:$WG_PORT
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
  chmod 600 "$CLIENT_DIR/$NAME.conf"

  # Add peer to the running interface AND persist it in wg0.conf
  wg set "$WG_IF" peer "$(cat "$CLIENT_DIR/$NAME.public.key")" allowed-ips "$addr/32"
  cat >> "$WG_DIR/$WG_IF.conf" <<EOF

# client: $NAME
[Peer]
PublicKey = $(cat "$CLIENT_DIR/$NAME.public.key")
AllowedIPs = $addr/32
EOF
  echo "[atom-vpn] Client '$NAME' created with address $addr."
fi

echo
echo "----- $CLIENT_DIR/$NAME.conf -----"
cat "$CLIENT_DIR/$NAME.conf"
echo "-----------------------------------"
echo "Scan this QR code with the Atom VPN / WireGuard app, or copy the .conf file:"
qrencode -t ansiutf8 < "$CLIENT_DIR/$NAME.conf"
