#!/bin/bash
# Installs the web interface of BornToShare on THIS server, published by Apache httpd (run as root, from the package
# made by scripts/web/build-web.sh: on the server of BornToShare, or copied to an annex web server).
#   - /opt/borntoshare/web: the interface (the one it replaces stays in web.previous, the rollback point);
#   - /opt/borntoshare/node: the Node.js of the package, when it has one (offline kit), else the one of the system;
#   - service b2s-web (Node.js on 127.0.0.1:3000, user b2s-web), its environment in /etc/borntoshare/web.env and
#     web.secrets (0640 root:b2s-web);
#   - /etc/httpd/conf.d/borntoshare.conf: HTTP without certificate (the default, HTTPS set later: CERT and KEY in
#     site.conf, from B2S_WEB_CERT and B2S_WEB_KEY of .env), else HTTPS with the certificate given, HTTP redirected;
#   - SELinux (httpd may reach the interface), firewalld (the port of the interface, and HTTP);
#   - checks: the configuration of httpd, then the sign-in page through httpd, then the services behind.
# B2S_STAGE=/dir writes the files under that directory and changes nothing on the system (review, tests).
set -euo pipefail
cd "$(dirname "$0")"

STAGE="${B2S_STAGE:-}"
value() { grep -E "^$1=" site.conf | tail -1 | cut -d= -f2-; }
SERVER_NAME=$(value SERVER_NAME); HTTPS_PORT=$(value HTTPS_PORT); CERT=$(value CERT); KEY=$(value KEY)
[[ "$SERVER_NAME" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Nom d'hôte invalide dans site.conf" >&2; exit 1; }
[[ "$HTTPS_PORT" =~ ^[0-9]+$ ]] || { echo "Port invalide dans site.conf" >&2; exit 1; }
# HTTPS with a certificate and its key, HTTP without (HTTPS_PORT is then the port of HTTP)
TLS=""
if [ -n "$CERT" ] && [ -n "$KEY" ]; then TLS=1
elif [ -n "$CERT$KEY" ]; then echo "Certificat et clé : les deux pour HTTPS, ou aucun pour HTTP (site.conf)" >&2; exit 1; fi
SCHEME=http; STANDARD=80
[ -z "$TLS" ] || { SCHEME=https; STANDARD=443; }
run() { if [ -n "$STAGE" ]; then echo "  (stage) $*"; else "$@"; fi; }

if [ -z "$STAGE" ]; then
  [ "$(id -u)" = 0 ] || { echo "À lancer en root (sudo)" >&2; exit 1; }
  # What this script does here, in the journal of this server too (never a password: it prints none)
  install -d -m 0750 /var/log/borntoshare
  exec > >(tee -a /var/log/borntoshare/install-web.log) 2>&1
  echo "== $(date -Is) install-web ${*:-}"
  # The Node.js of the package (offline kit) when it has one: installed with the interface, never downloaded
  if [ -x node/bin/node ]; then NODE=/opt/borntoshare/node/bin/node; NODE_CHECK=node/bin/node; else NODE=$(command -v node || true); NODE_CHECK=$NODE; fi
  [ -n "$NODE" ] || { echo "Node.js introuvable : dnf module install nodejs:26 (ou le paquet de l'interface du kit hors ligne, qui le contient)" >&2; exit 1; }
  # The Node.js of the kit needs libatomic (BaseOS): said plainly instead of « error while loading shared libraries »
  "$NODE_CHECK" --version >/dev/null 2>&1 || { echo "Node.js ne démarre pas sur ce serveur ($("$NODE_CHECK" --version 2>&1 | tail -1)) : dnf install libatomic" >&2; exit 1; }
  major=$("$NODE_CHECK" -p 'process.versions.node.split(".")[0]')
  [ "$major" -ge 26 ] || { echo "Node.js $major trop ancien : 26 au moins (dnf module install nodejs:26)" >&2; exit 1; }
  command -v httpd >/dev/null || { echo "httpd introuvable : dnf install httpd" >&2; exit 1; }
  if [ -n "$TLS" ]; then
    [ -e /etc/httpd/conf.modules.d/00-ssl.conf ] || { echo "mod_ssl absent (HTTPS) : dnf install mod_ssl" >&2; exit 1; }
    [ -f "$CERT" ] || { echo "Certificat $CERT introuvable sur ce serveur" >&2; exit 1; }
    [ -f "$KEY" ] || { echo "Clé $KEY introuvable sur ce serveur" >&2; exit 1; }
  fi
  id b2s-web >/dev/null 2>&1 || useradd --system --home-dir /opt/borntoshare/web --shell /sbin/nologin b2s-web
else
  NODE=/usr/bin/node
fi

WEB="$STAGE/opt/borntoshare/web"
ETC="$STAGE/etc/borntoshare"
install -d -m 0755 "$STAGE/opt/borntoshare"
# /etc/borntoshare may hold the native services too (b2s): crossed by both accounts, each file keeps its owner. Giving
# the directory to b2s-web locked b2s out: its services failed at their next start (reboot included)
install -d -m 0751 "$ETC"
# The Node.js of the package (offline kit): beside the interface, replaced with it
if [ -x node/bin/node ]; then
  rm -rf "$STAGE/opt/borntoshare/node.next"
  cp -r node "$STAGE/opt/borntoshare/node.next"
  rm -rf "$STAGE/opt/borntoshare/node"
  mv "$STAGE/opt/borntoshare/node.next" "$STAGE/opt/borntoshare/node"
  chmod -R a+rX,go-w "$STAGE/opt/borntoshare/node"
  [ -z "$STAGE" ] || NODE=/opt/borntoshare/node/bin/node
fi
# The interface: the running one becomes the rollback point
rm -rf "$WEB.next"
cp -r app "$WEB.next"
if [ -d "$WEB" ]; then rm -rf "$WEB.previous"; mv "$WEB" "$WEB.previous"; fi
mv "$WEB.next" "$WEB"
chmod -R a+rX,go-w "$WEB"
install -m 0640 web.env "$ETC/web.env"
install -m 0640 web.secrets "$ETC/web.secrets"
if [ -z "$STAGE" ]; then chown root:root "$ETC"; chown root:b2s-web "$ETC/web.env" "$ETC/web.secrets"; fi

install -d "$STAGE/etc/systemd/system"
cat > "$STAGE/etc/systemd/system/b2s-web.service" <<UNIT
[Unit]
Description=BornToShare : interface web
After=network-online.target
Wants=network-online.target

[Service]
User=b2s-web
Group=b2s-web
WorkingDirectory=/opt/borntoshare/web
EnvironmentFile=/etc/borntoshare/web.env
EnvironmentFile=/etc/borntoshare/web.secrets
ExecStart=$NODE build/index.js
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
CapabilityBoundingSet=

[Install]
WantedBy=multi-user.target
UNIT

install -d "$STAGE/etc/httpd/conf.d"
if [ -n "$TLS" ]; then
  LISTEN=""
  [ "$HTTPS_PORT" = 443 ] || LISTEN="Listen $HTTPS_PORT https"
  HTTPS_SUFFIX=""
  [ "$HTTPS_PORT" = 443 ] || HTTPS_SUFFIX=":$HTTPS_PORT"
  cat > "$STAGE/etc/httpd/conf.d/borntoshare.conf" <<VHOST
# BornToShare (scripts/web/install-web.sh): rewritten at each deployment
$LISTEN
<VirtualHost *:$HTTPS_PORT>
  ServerName $SERVER_NAME
  SSLEngine on
  SSLCertificateFile    $CERT
  SSLCertificateKeyFile $KEY
  Protocols h2 http/1.1
  ProxyPreserveHost On
  ProxyTimeout 300
  ProxyPass        / http://127.0.0.1:3000/
  ProxyPassReverse / http://127.0.0.1:3000/
  RequestHeader set X-Forwarded-Proto "https"
  Header always set Strict-Transport-Security "max-age=31536000"
</VirtualHost>
<VirtualHost *:80>
  ServerName $SERVER_NAME
  Redirect permanent / https://$SERVER_NAME$HTTPS_SUFFIX/
</VirtualHost>
VHOST
else
  # HTTP (the default until a certificate is given): the same publication, without TLS nor HSTS
  LISTEN=""
  [ "$HTTPS_PORT" = 80 ] || LISTEN="Listen $HTTPS_PORT http"
  cat > "$STAGE/etc/httpd/conf.d/borntoshare.conf" <<VHOST
# BornToShare (scripts/web/install-web.sh): rewritten at each deployment. HTTP: B2S_WEB_CERT and B2S_WEB_KEY in .env,
# then make deploy, to publish it in HTTPS
$LISTEN
<VirtualHost *:$HTTPS_PORT>
  ServerName $SERVER_NAME
  ProxyPreserveHost On
  ProxyTimeout 300
  ProxyPass        / http://127.0.0.1:3000/
  ProxyPassReverse / http://127.0.0.1:3000/
  RequestHeader set X-Forwarded-Proto "http"
</VirtualHost>
VHOST
fi

if [ -n "$STAGE" ]; then echo "  (stage) fichiers écrits sous $STAGE"; exit 0; fi

# SELinux: httpd forwards to the interface on 127.0.0.1:3000; the certificate gets the label httpd reads
if [ "$(getenforce 2>/dev/null || echo Disabled)" != Disabled ]; then
  [ "$(getsebool httpd_can_network_connect | awk '{print $3}')" = on ] || setsebool -P httpd_can_network_connect 1
  [ -z "$TLS" ] || restorecon -F "$CERT" "$KEY" 2>/dev/null || true
  if [ "$HTTPS_PORT" != "$STANDARD" ]; then semanage port -a -t http_port_t -p tcp "$HTTPS_PORT" 2>/dev/null || true; fi
fi
if systemctl is-active -q firewalld; then
  firewall-cmd -q --permanent --add-service=http
  if [ "$HTTPS_PORT" = 443 ]; then firewall-cmd -q --permanent --add-service=https
  elif [ "$HTTPS_PORT" != 80 ]; then firewall-cmd -q --permanent --add-port="$HTTPS_PORT/tcp"; fi
  firewall-cmd -q --reload
fi

# A server where httpd never started: the default certificate of mod_ssl (ssl.conf) is made by httpd-init.service
# at its first start, and httpd -t refuses the configuration until then
if [ ! -s /etc/pki/tls/certs/localhost.crt ] && [ -x /usr/libexec/httpd-ssl-gencerts ]; then
  systemctl start httpd-init.service 2>/dev/null || /usr/libexec/httpd-ssl-gencerts
fi
httpd -t
systemctl daemon-reload
systemctl enable -q b2s-web httpd
systemctl restart b2s-web
systemctl reload-or-restart httpd

# Checks: the interface, through httpd, then what it calls
ok=""
for _ in $(seq 1 20); do
  code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "$SERVER_NAME:$HTTPS_PORT:127.0.0.1" "$SCHEME://$SERVER_NAME:$HTTPS_PORT/login" || true)
  if [ "$code" = 200 ]; then ok=1; break; fi
  sleep 2
done
[ -n "$ok" ] || { echo "L'interface ne répond pas par httpd (dernier code : ${code:-aucun}) : journalctl -u b2s-web" >&2; exit 1; }
echo "  $SCHEME://$SERVER_NAME$([ "$HTTPS_PORT" = "$STANDARD" ] || echo ":$HTTPS_PORT") répond$([ -n "$TLS" ] || echo " (HTTP : B2S_WEB_CERT et B2S_WEB_KEY dans .env puis make deploy pour HTTPS)")"
for name in B2S_AUTH_URL B2S_CORE_URL; do
  url=$(grep -E "^$name=" web.env | cut -d= -f2-)
  probe="${url%/api}/health"
  # The services were just (re)started by the deployment: the core may still be starting, so a minute before failing
  reached=""
  for _ in $(seq 1 30); do
    if curl -s -o /dev/null -m 5 "$probe"; then reached=1; break; fi
    sleep 2
  done
  if [ -n "$reached" ]; then echo "  $name joignable ($probe)"; else echo "  $name injoignable depuis ce serveur : $probe (pare-feu ?)" >&2; exit 1; fi
done
