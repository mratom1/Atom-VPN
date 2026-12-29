#!/usr/bin/env bash
# Atom VPN — server self-test. Checks every layer that causes
# "connected but no internet": interface, forwarding, NAT, firewall, DNS.
set -u
WG_IF="${WG_IF:-wg0}"
WG_PORT="${WG_PORT:-51820}"
fail=0
ok()   { echo "  OK   $*"; }
bad()  { echo "  FAIL $*"; fail=1; }

echo "[atom-vpn] Self-test"
ip link show "$WG_IF" >/dev/null 2>&1 && ok "interface $WG_IF exists" || bad "interface $WG_IF missing (wg-quick up $WG_IF)"
wg show "$WG_IF" >/dev/null 2>&1 && ok "wg show works, listening UDP $(wg show $WG_IF listen-port 2>/dev/null)" || bad "wg show failed"
[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" = "1" ] && ok "net.ipv4.ip_forward=1" || bad "ip_forward is OFF — clients get no internet"
iptables -t nat -S POSTROUTING 2>/dev/null | grep -q MASQUERADE && ok "NAT MASQUERADE rule present" || bad "NAT MASQUERADE missing — clients get no internet"
iptables -S FORWARD 2>/dev/null | grep -q "$WG_IF" && ok "FORWARD rules for $WG_IF present" || bad "FORWARD rules missing"
ss -lun 2>/dev/null | grep -q ":$WG_PORT" && ok "UDP $WG_PORT listening" || bad "UDP $WG_PORT not listening"
ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 && ok "server can ping 1.1.1.1" || bad "server itself has no internet"
getent hosts example.com >/dev/null 2>&1 && ok "server DNS resolves" || bad "server DNS broken"
curl -fsS4 --max-time 10 https://api.ipify.org >/dev/null 2>&1 && ok "server HTTPS works" || bad "server HTTPS failed"

echo "[atom-vpn] Peers / latest handshakes:"
wg show "$WG_IF" latest-handshakes 2>/dev/null | while read -r key ts; do
  if [ "${ts:-0}" -gt 0 ] 2>/dev/null; then echo "  peer ${key:0:12}… last handshake $(date -d "@$ts" '+%F %T' 2>/dev/null || echo "$ts")";
  else echo "  peer ${key:0:12}… NO handshake yet (client has not connected, or UDP $WG_PORT blocked by VPS/cloud firewall)"; fi
done

if [ "$fail" -eq 0 ]; then echo "[atom-vpn] All server checks passed. If a client still has no internet, check the README troubleshooting list (cloud firewall UDP $WG_PORT, client AllowedIPs/DNS/MTU)."
else echo "[atom-vpn] Some checks FAILED — fix the FAIL lines above, then re-run: sudo bash install.sh"; fi
exit "$fail"
