#!/usr/bin/env bash
# ResiFive 面板安装脚本 v0.1
# 在目标机上以 root 跑。幂等:重复跑会重建服务与 nginx 配置,
# 账号已存在时不覆盖密码。
#
# 用法:
#   PANEL_DOMAIN=panel.example.com bash install-panel.sh
#   PANEL_DOMAIN=panel.example.com PANEL_PORT=18081 bash install-panel.sh
#
# 要求:面板文件(panel.py、static/、setup_auth.py)与本脚本同目录;
#      Let's Encrypt 证书已在 /var/lib/aimilivpn-acme/<域名>_ecc/ 里
#      (fullchain.cer + .key),证书由 acme.sh 管,不动它。
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑。

set -euo pipefail

PANEL_DIR="/opt/resifive/panel"
PANEL_PORT="${PANEL_PORT:-18081}"
PANEL_DOMAIN="${PANEL_DOMAIN:-}"
NGINX_CONF="/etc/nginx/conf.d/resifive-panel.conf"

if [ "$(id -u)" -ne 0 ]; then
    echo "请用 root 跑这个脚本"; exit 1
fi
if [ -z "$PANEL_DOMAIN" ]; then
    echo "须指定面板域名: PANEL_DOMAIN=你的域名 bash install-panel.sh"
    echo "例如: PANEL_DOMAIN=panel.example.com bash install-panel.sh"
    exit 1
fi
if [ ! -f "$(dirname "$0")/panel.py" ]; then
    echo "找不到 panel.py,请在 panel/ 目录里跑这个脚本"; exit 1
fi

# 证书:只读,不动。先核对 fullchain.cer 和 key 都在,再写 nginx 配置。
CERT_DIR="/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc"
CERT_FILE="${CERT_DIR}/fullchain.cer"
KEY_FILE="$(ls "${CERT_DIR}"/*.key 2>/dev/null | head -n 1 || true)"
if [ ! -f "$CERT_FILE" ] || [ -z "$KEY_FILE" ] || [ ! -f "$KEY_FILE" ]; then
    echo "证书不全: ${CERT_DIR}/ 里须有 fullchain.cer 和 .key"
    echo "先确认证书在,再装面板(证书由 acme.sh 管,本脚本不动它)"
    exit 1
fi
echo "证书: $CERT_FILE / $KEY_FILE (只读使用)"

echo "[1/5] 拷面板文件到 ${PANEL_DIR}…"
mkdir -p "$PANEL_DIR"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "$SCRIPT_DIR" != "$PANEL_DIR" ]; then
    cp "$SCRIPT_DIR/panel.py" "$SCRIPT_DIR/setup_auth.py" "$PANEL_DIR/"
    rm -rf "$PANEL_DIR/static"
    cp -r "$SCRIPT_DIR/static" "$PANEL_DIR/"
fi
chmod +x "$PANEL_DIR/panel.py"
python3 -m py_compile "$PANEL_DIR/panel.py" "$PANEL_DIR/setup_auth.py"

echo "[2/5] 建面板账号(只存哈希)…"
# 账号文件在 /root/.local/share/resifive/panel-auth.json(600)。
# 已存在就不覆盖,密码只在第一次生成时打印一次。
python3 "$PANEL_DIR/setup_auth.py"

echo "[3/5] 写 systemd 服务 resifive-panel…"
cat > /etc/systemd/system/resifive-panel.service <<EOF
[Unit]
Description=ResiFive web panel
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=${PANEL_DIR}
Environment=PANEL_PORT=${PANEL_PORT}
Environment=RF_STATE_DIR=/root/.local/share/resifive
ExecStart=/usr/bin/python3 ${PANEL_DIR}/panel.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable resifive-panel

echo "[4/5] 写 nginx 反代配置(只加面板这一份,不动别的)…"
cat > "$NGINX_CONF" <<EOF
# ResiFive 面板反代(由 install-panel.sh 生成)
# 只监听本地域名,面板本身只绑 127.0.0.1:${PANEL_PORT}
server {
    listen 80;
    server_name ${PANEL_DOMAIN};
    return 301 https://\$host\$request_uri;
}
server {
    listen 443 ssl;
    server_name ${PANEL_DOMAIN};
    ssl_certificate ${CERT_FILE};
    ssl_certificate_key ${KEY_FILE};
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 1m;
    location / {
        proxy_pass http://127.0.0.1:${PANEL_PORT};
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_http_version 1.1;
    }
}
EOF
nginx -t
systemctl reload nginx

echo "[5/5] 启动面板…"
systemctl restart resifive-panel
sleep 2
if systemctl is-active --quiet resifive-panel; then
    echo "面板已启动: https://${PANEL_DOMAIN}/ (用户名见上,密码只打印过一次)"
else
    echo "面板没起来,看日志: journalctl -u resifive-panel -n 50"
    exit 1
fi
echo
echo "注意:证书续期仍靠 acme.sh(旧的每日 03:23 cron 已随 AimiliVPN 删掉),"
echo "证书到期前要在面板 v0.2 里把续期接上,目前证书有效期到 2027-03-10。"
