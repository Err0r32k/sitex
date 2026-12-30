#!/bin/bash
# vpn-doctor — test everything, optionally repair what is safe to repair.
#   vpn-doctor          : test only (nothing is changed)
#   vpn-doctor --fix    : test, repair, restart services, test again
# Optional: VPN_REPO=https://raw.githubusercontent.com/<user>/<repo>/<branch>/  (must end with /)

[[ "${EUID:-$(id -u)}" -ne 0 ]] && { echo "Run as root"; exit 1; }
FIX=0; [[ "${1:-}" == "--fix" ]] && FIX=1
REPO="${VPN_REPO:-https://raw.githubusercontent.com/Err0r32k/sitex/main/}"
[[ "$REPO" == */ ]] || REPO="${REPO}/"
R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; N=$'\e[0m'
BAD=0; WARN=0
ok()   { echo "${G}[ OK ]${N} $*"; }
bad()  { echo "${R}[FAIL]${N} $*"; BAD=$((BAD+1)); }
warn() { echo "${Y}[WARN]${N} $*"; WARN=$((WARN+1)); }
fixd() { echo "${Y}[FIXED]${N} $*"; }

dl() { # safe download: never leaves an empty file
    local out="$1" url="$2" tmp; tmp="$(mktemp)" || return 1
    if wget -q --timeout=30 --tries=3 -O "$tmp" "$url" && [[ -s "$tmp" ]]; then
        mv -f "$tmp" "$out"; return 0
    fi
    rm -f "$tmp"; return 1
}

DOMAIN="$(cat /etc/xray/domain 2>/dev/null)"
MYIP="$(wget -qO- --timeout=8 ipv4.icanhazip.com 2>/dev/null)"
S=/usr/local/sbin; L=/usr/local/lib/vpn_script

# ---------- source of each helper (name -> path in repo) ----------
declare -A SRC=(
 [cf-setup]=scripts/cf-setup.sh [apply-routing]=scripts/apply-routing.sh [apply-paths]=scripts/apply-paths.sh
 [cert-renew]=scripts/cert-renew.sh [reload-stack]=scripts/reload-stack.sh [httpcustom-export]=scripts/httpcustom-export.sh
 [httpcustom-export-v5]=scripts/httpcustom-export-v5.sh [reality-setup]=scripts/reality-setup.sh [cf-tunnel]=scripts/cf-tunnel.sh
 [sub-manage]=scripts/sub-manage.sh [apply-env]=scripts/apply-env.sh [preflight]=scripts/preflight.sh
 [health-check]=health-check.sh [httpc-lib]=lib/httpcustom.sh [vpn-doctor]=scripts/doctor.sh )
LIBS="common.sh cloudflare.sh linkgen.sh routing.sh httpcustom.sh config.defaults"
HCJ="index.json payloads.json sni.json proxies.json profiles.json"

echo "=== 1. Files present and not empty ==="
for n in "${!SRC[@]}"; do
    if [[ ! -s "$S/$n" ]]; then
        if (( FIX )) && dl "$S/$n" "$REPO${SRC[$n]}"; then chmod +x "$S/$n"; fixd "downloaded $n"
        else bad "$S/$n missing/empty"; fi
    fi
done
mkdir -p $L/httpcustom
for f in $LIBS; do
    if [[ ! -s "$L/$f" ]]; then
        if (( FIX )) && dl "$L/$f" "${REPO}lib/$f"; then fixd "downloaded lib/$f"; else bad "$L/$f missing/empty"; fi
    fi
done
for f in $HCJ; do
    if [[ ! -s "$L/httpcustom/$f" ]]; then
        if (( FIX )) && dl "$L/httpcustom/$f" "${REPO}lib/httpcustom/$f"; then fixd "downloaded httpcustom/$f"; else bad "$L/httpcustom/$f missing/empty"; fi
    fi
done
[[ -s /etc/vpn_script/config ]] || { if (( FIX )) && [[ -s $L/config.defaults ]]; then mkdir -p /etc/vpn_script; cp $L/config.defaults /etc/vpn_script/config; fixd "created /etc/vpn_script/config"; else bad "/etc/vpn_script/config missing"; fi; }
chmod +x $S/* 2>/dev/null
for f in /etc/xray/config.json /etc/haproxy/haproxy.cfg /etc/nginx/nginx.conf /etc/nginx/conf.d/xray.conf /etc/nginx/conf.d/decoy.conf /etc/nginx/conf.d/cloudflare-ips.conf /usr/bin/ws /usr/bin/tun.conf; do
    [[ -s "$f" ]] && ok "$f" || bad "$f missing/empty"
done
if [[ ! -s /etc/nginx/conf.d/cloudflare-ips.conf ]] && (( FIX )); then
    echo 'set_real_ip_from 127.0.0.1;' > /etc/nginx/conf.d/cloudflare-ips.conf; fixd "created cloudflare-ips.conf"; BAD=$((BAD-1))
fi

echo; echo "=== 2. Known script bugs ==="
if grep -qE '^readonly VPN_' $L/common.sh 2>/dev/null; then
    if (( FIX )); then sed -i 's/^readonly //' $L/common.sh; fixd "common.sh: removed readonly (caused 'readonly variable' loop)"
    else bad "common.sh has readonly VPN_* (causes 'readonly variable' loop)"; fi
else ok "common.sh readonly bug not present"; fi
if [[ -f /etc/systemd/system/xray.service ]] && ! grep -q '^\[Unit\]' /etc/systemd/system/xray.service; then
    if (( FIX )); then
        cat >/etc/systemd/system/xray.service <<'EOF'
[Unit]
Description=Xray Service
Documentation=https://github.com
After=network.target nss-lookup.target

[Service]
User=www-data
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload; fixd "xray.service: added missing [Unit] header (xray could not start)"
    else bad "xray.service has no [Unit] header (xray cannot start)"; fi
else ok "xray.service header"; fi
if grep -q 'bind \*:222-1000' /etc/haproxy/haproxy.cfg 2>/dev/null; then
    if (( FIX )); then sed -i 's/^\(\s*\)bind \*:222-1000 tfo/\1bind *:222-442 tfo\n\1bind *:444-1000 tfo/' /etc/haproxy/haproxy.cfg; fixd "haproxy: multiport range no longer overlaps :443"
    else warn "haproxy multiport range 222-1000 overlaps :443"; fi
fi
# broken menu scripts (syntax errors in the original release)
for f in delexp trialtr user-vless reality-setup; do
    [[ -f $S/$f ]] || continue
    chk="$(bash -n "$S/$f" 2>&1)"
    if [[ -z "$chk" ]]; then ok "syntax $f"; continue; fi
    if (( FIX )); then
        python3 - "$S/$f" "$f" <<'PY'
import sys,re
p,n=sys.argv[1],sys.argv[2]; s=open(p,encoding='utf-8').read()
if n=='delexp': s=s.replace('$ (($userexp * 86400 ))','$(( userexp * 86400 ))')
elif n=='reality-setup': s=s.replace('"$REALITY_CFG)" \\','"$REALITY_CFG")" \\')
elif n=='trialtr':
    L=s.rstrip('\n').split('\n')
    if L[-1]=='fi': L=L[:-1]
    s='\n'.join(L)+'\n'
elif n=='user-vless':
    L=s.split('\n'); links=[l for l in L if l.startswith('vlesslink') and '="vless://' in l]
    L=[l for l in L if l not in links]
    i=next(k for k,l in enumerate(L) if l.startswith('cat >/var/www/html/vless-$user.txt <<-END'))
    L[i:i]=links
    j=next(k for k,l in enumerate(L) if k>i and l=='clear'); L.insert(j,'END')
    s='\n'.join(L).replace('  grpc-opts:\n  grpc-mode: gun\n    grpc-service-name','  grpc-opts:\n    grpc-service-name')
open(p,'w',encoding='utf-8').write(s)
PY
        [[ -z "$(bash -n "$S/$f" 2>&1)" ]] && fixd "repaired syntax of $f" || bad "$f still has a syntax error"
    else bad "syntax error in $S/$f"; fi
done
# the old message told people to run a command that does not exist
grep -q "httpc-export-v5" $S/addssh 2>/dev/null && (( FIX )) && sed -i 's/httpc-export-v5/httpcustom-export-v5/g' $S/addssh $L/httpcustom.sh 2>/dev/null && fixd "addssh: correct export command name"

echo; echo "=== 3. Certificate ==="
if [[ -s /etc/xray/xray.crt && -s /etc/xray/xray.key ]]; then
    ok "xray.crt / xray.key present"
    exp="$(openssl x509 -enddate -noout -in /etc/xray/xray.crt 2>/dev/null | cut -d= -f2)"
    [[ -n "$exp" ]] && ok "expires: $exp" || bad "xray.crt is not a valid certificate"
    [[ -f /etc/xray/.selfsigned ]] && warn "temporary self-signed cert — run: vpn-doctor --issue"
else
    bad "xray.crt/xray.key missing or empty (nginx + haproxy cannot start)"
fi
# build hap.pem whenever the pair is good
if [[ -s /etc/xray/xray.crt && -s /etc/xray/xray.key ]]; then
    want="$(cat /etc/xray/xray.crt /etc/xray/xray.key | md5sum)"; have="$(md5sum < /etc/haproxy/hap.pem 2>/dev/null)"
    if [[ "$want" != "$have" ]]; then
        if (( FIX )); then cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem; fixd "rebuilt /etc/haproxy/hap.pem"
        else bad "/etc/haproxy/hap.pem missing or out of date"; fi
    else ok "hap.pem matches certificate"; fi
fi
# issue a real cert when asked
if [[ "${1:-}" == "--issue" || "${2:-}" == "--issue" ]]; then
    A=/root/.acme.sh/acme.sh
    if [[ -n "$DOMAIN" && "$(getent hosts "$DOMAIN" | awk '{print $1; exit}')" == "$MYIP" ]]; then
        [[ -x $A ]] || { mkdir -p /root/.acme.sh; dl $A https://raw.githubusercontent.com/acmesh-official/acme.sh/master/acme.sh && chmod +x $A; }
        systemctl stop nginx haproxy 2>/dev/null
        $A --set-default-ca --server letsencrypt >/dev/null 2>&1
        $A --issue -d "$DOMAIN" --standalone -k ec-384 --force && \
        $A --installcert -d "$DOMAIN" --fullchainpath /etc/xray/xray.crt --keypath /etc/xray/xray.key --ecc && \
        { cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem; rm -f /etc/xray/.selfsigned; chmod 644 /etc/xray/xray.*; fixd "real Let's Encrypt certificate installed"; FIX=1; } \
        || bad "certificate issue failed (see messages above)"
    else bad "DNS of $DOMAIN does not point to this VPS ($MYIP) — fix DNS / open port 80 first"; fi
fi
if [[ ! -s /etc/xray/xray.crt && $FIX -eq 1 && -n "$DOMAIN" ]]; then
    openssl req -x509 -nodes -newkey rsa:2048 -days 30 -subj "/CN=$DOMAIN" -keyout /etc/xray/xray.key -out /etc/xray/xray.crt >/dev/null 2>&1 \
      && { touch /etc/xray/.selfsigned; chmod 644 /etc/xray/xray.*; cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem; fixd "temporary self-signed cert created so services can start (run: vpn-doctor --fix --issue)"; }
fi

echo; echo "=== 4. Config tests ==="
nginx -t >/tmp/nginx.t 2>&1 && ok "nginx -t" || { bad "nginx -t: $(tail -2 /tmp/nginx.t | tr '\n' ' ')"; }
haproxy -c -f /etc/haproxy/haproxy.cfg >/tmp/hap.t 2>&1 && ok "haproxy -c" || { bad "haproxy -c: $(grep -m2 -E 'ALERT|ERROR' /tmp/hap.t | tr '\n' ' ')"; }
if command -v xray >/dev/null; then
    xray run -test -config /etc/xray/config.json >/tmp/xray.t 2>&1 && ok "xray -test" || bad "xray -test: $(tail -3 /tmp/xray.t | tr '\n' ' ')"
else bad "xray binary not found"; fi
python3 -c "import json;json.load(open('/etc/xray/config.json'))" 2>/dev/null && ok "config.json is valid JSON" || bad "config.json invalid JSON"

if (( FIX )); then
    echo; echo "=== 5. Restart services ==="
    systemctl daemon-reload
    for u in xray nginx haproxy ws dropbear ssh fail2ban; do systemctl enable "$u" >/dev/null 2>&1; systemctl restart "$u" 2>/dev/null; done
    sleep 2
fi

echo; echo "=== 6. Services ==="
for u in ssh dropbear nginx haproxy xray ws fail2ban cron; do
    if systemctl is-active --quiet "$u"; then ok "$u active"
    else bad "$u NOT active  → journalctl -u $u -n 8 --no-pager | tail -4:"; journalctl -u "$u" -n 6 --no-pager 2>/dev/null | tail -4 | sed 's/^/        /'; fi
done

echo; echo "=== 7. Listening ports ==="
for pr in 22:sshd 80:haproxy 443:haproxy 8880:haproxy 8080:haproxy 81:nginx 143:dropbear 109:dropbear; do
    p=${pr%%:*}; want=${pr##*:}
    line="$(ss -tlnpH 2>/dev/null | awk -v p=":$p" '$4 ~ p"$" {print}' | head -1)"
    if [[ -z "$line" ]]; then bad "port $p not listening (expected $want)"
    elif grep -q "$want" <<<"$line"; then ok "port $p ← $want"
    else warn "port $p held by: $(sed -E 's/.*users:\(\("([^"]+)".*/\1/' <<<"$line") (expected $want)"; fi
done

echo; echo "=== 8. Domain / DNS ==="
if [[ -n "$DOMAIN" ]]; then
    d_ip="$(getent hosts "$DOMAIN" | awk '{print $1; exit}')"
    [[ "$d_ip" == "$MYIP" ]] && ok "$DOMAIN → $d_ip (this VPS)" || warn "$DOMAIN → ${d_ip:-no answer}, this VPS is ${MYIP:-unknown} (ok only if Cloudflare proxy is ON)"
else bad "/etc/xray/domain empty"; fi

echo; echo "=== 9. End-to-end WebSocket handshake (expect 101) ==="
for pt in 80 8880; do
    r="$(printf 'GET / HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n' "${DOMAIN:-localhost}" | timeout 4 nc -w3 127.0.0.1 $pt 2>/dev/null | head -1 | tr -d '\r')"
    [[ "$r" == *101* ]] && ok "port $pt → $r" || warn "port $pt → ${r:-no response}"
done
r="$(printf 'GET / HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n' "$DOMAIN" | timeout 5 openssl s_client -quiet -connect 127.0.0.1:443 -servername "$DOMAIN" 2>/dev/null | head -1 | tr -d '\r')"
[[ "$r" == *101* ]] && ok "port 443 (TLS) → $r" || warn "port 443 (TLS) → ${r:-no response}"

echo; echo "=== Result: ${BAD} failed, ${WARN} warnings ==="
if (( BAD == 0 )); then echo "${G}All required checks passed.${N}"
elif (( FIX == 0 )); then echo "Run:  vpn-doctor --fix   (repairs known problems, then re-tests)"
else echo "${R}Some items still fail — send a screenshot of the [FAIL] lines.${N}"; fi
exit $(( BAD > 0 ))
