#!/usr/bin/env bash
# ResiFive 面板安装脚本 v0.1
# 在目标机上以 root 跑。幂等:重复跑会重建服务与 nginx 配置,
# 账号已存在时不覆盖密码。
#
# 用法:
#   PANEL_DOMAIN=panel.example.com bash install-panel.sh
#   PANEL_DOMAIN=panel.example.com PANEL_PORT=18081 bash install-panel.sh
#
# 要求:二进制模式(默认发布)先跑 install.sh 装好
#      /opt/resifive/lib/panel/resifive-panel,本脚本同目录有 static/;
#      开发模式面板文件(panel.py、static/、setup_auth.py)与本脚本同目录。
#      Let's Encrypt 证书已在 /var/lib/aimilivpn-acme/<域名>_ecc/ 里
#      (fullchain.cer + .key),证书由 acme.sh 管,不动它。
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑。

set -euo pipefail

PANEL_DIR="/opt/resifive/panel"
PANEL_BINARY="/opt/resifive/lib/panel/resifive-panel"
SCRIPT_DIR_EARLY="$(cd "$(dirname "$0")" && pwd)"
if [ -x "$PANEL_BINARY" ]; then
    PANEL_MODE="binary"
elif [ -f "$SCRIPT_DIR_EARLY/panel.py" ]; then
    PANEL_MODE="source"
else
    PANEL_MODE=""
fi
PANEL_PORT="${PANEL_PORT:-18081}"
PANEL_HTTPS_PORT="${PANEL_HTTPS_PORT:-8444}"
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
# M15:PANEL_DOMAIN/PANEL_PORT 来自环境变量,原样拼进 nginx/systemd/
# 证书路径。先校验:域名只允许字母数字点横、须含点、长度有限,端口
# 须是纯数字 1-65535,否则含空格/换行/分号可注入 nginx 指令或穿越目录。
if ! printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$'; then
    echo "PANEL_DOMAIN 不合法:只允许字母、数字、点、横线: $PANEL_DOMAIN"
    exit 1
fi
case "$PANEL_DOMAIN" in
    *.*) ;;
    *) echo "PANEL_DOMAIN 须是完整域名(含点): $PANEL_DOMAIN"; exit 1 ;;
esac
if [ "${#PANEL_DOMAIN}" -gt 253 ]; then
    echo "PANEL_DOMAIN 太长(>253): $PANEL_DOMAIN"; exit 1
fi
case "$PANEL_PORT" in
    ''|*[!0-9]*) echo "PANEL_PORT 须是纯数字: $PANEL_PORT"; exit 1 ;;
esac
if [ "$PANEL_PORT" -lt 1 ] || [ "$PANEL_PORT" -gt 65535 ]; then
    echo "PANEL_PORT 须在 1-65535 之间: $PANEL_PORT"; exit 1
fi
case "$PANEL_HTTPS_PORT" in
    ''|*[!0-9]*) echo "PANEL_HTTPS_PORT 须是纯数字: $PANEL_HTTPS_PORT"; exit 1 ;;
esac
if [ "$PANEL_HTTPS_PORT" -lt 1 ] || [ "$PANEL_HTTPS_PORT" -gt 65535 ]; then
    echo "PANEL_HTTPS_PORT 须在 1-65535 之间: $PANEL_HTTPS_PORT"; exit 1
fi
if [ -z "$PANEL_MODE" ]; then
    echo "找不到面板程序:先跑 install.sh 装二进制,或在源码 panel/ 目录里跑本脚本"
    exit 1
fi
echo "面板模式: $PANEL_MODE"

# 证书:只读,不动。先核对 fullchain.cer 和 key 都在,再写 nginx 配置。
CERT_DIR="/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc"
CERT_FILE="${CERT_DIR}/fullchain.cer"
# M15/L13:私钥文件名固定为 <域名>.key,不再 glob 取首个(多证书时取
# 哪个不确定)。若真实文件名不是这个,安装会直接报错停下,比静默用
# 错密钥安全;续期脚本(--install-cert)也写同一个固定名,两边一致。
KEY_FILE="${CERT_DIR}/${PANEL_DOMAIN}.key"
if [ ! -f "$CERT_FILE" ] || [ ! -f "$KEY_FILE" ]; then
    echo "证书不全: ${CERT_DIR}/ 里须有 fullchain.cer 和 ${PANEL_DOMAIN}.key"
    echo "先确认证书在,再装面板(证书由 acme.sh 管,本脚本不动它)"
    exit 1
fi
# L13:校验私钥与证书是同一对(比对公钥),错配的证书装上去 nginx 也起不来。
if command -v openssl >/dev/null 2>&1; then
    _cert_pub="$(openssl x509 -in "$CERT_FILE" -pubkey -noout 2>/dev/null)"
    _key_pub="$(openssl pkey -in "$KEY_FILE" -pubout 2>/dev/null)"
    if [ -z "$_cert_pub" ] || [ -z "$_key_pub" ] || [ "$_cert_pub" != "$_key_pub" ]; then
        echo "证书与私钥不匹配: $CERT_FILE 与 $KEY_FILE 不是同一对,退出"
        exit 1
    fi
    echo "证书与私钥已核对是同一对"
else
    echo "警告:本机没装 openssl,跳过证书/私钥匹配校验(nginx -t 还会再拦一道)"
fi
echo "证书: $CERT_FILE / $KEY_FILE (只读使用)"

echo "[1/6] 拷面板文件到 ${PANEL_DIR}…"
mkdir -p "$PANEL_DIR"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "$SCRIPT_DIR" != "$PANEL_DIR" ]; then
    # L13:覆盖前备份旧 static/ 与旧 panel.py/setup_auth.py,带时间戳,
    # 装坏了能回滚。备份放在 ${PANEL_DIR}.bak-<时间>,卸载时随
    # /opt/resifive 一起删。
    if [ -d "$PANEL_DIR/static" ] || [ -f "$PANEL_DIR/panel.py" ]; then
        _panel_bak="${PANEL_DIR}.bak-$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$_panel_bak"
        [ -d "$PANEL_DIR/static" ] && cp -a "$PANEL_DIR/static" "$_panel_bak/"
        [ -f "$PANEL_DIR/panel.py" ] && cp -a "$PANEL_DIR/panel.py" "$_panel_bak/"
        [ -f "$PANEL_DIR/setup_auth.py" ] && cp -a "$PANEL_DIR/setup_auth.py" "$_panel_bak/"
        # C-N8: 备份补上 nginx 配置、systemd 单元、续期 cron——只备
        # 面板文件,回滚时 nginx/服务配不回来。
        [ -f "$NGINX_CONF" ] && cp -a "$NGINX_CONF" "$_panel_bak/"
        [ -f /etc/systemd/system/resifive-panel.service ] && cp -a /etc/systemd/system/resifive-panel.service "$_panel_bak/"
        [ -f /etc/cron.d/resifive-cert-renew ] && cp -a /etc/cron.d/resifive-cert-renew "$_panel_bak/"
        echo "  已备份旧面板文件: $_panel_bak"
        # C-N5: 备份目录加清理,只留最近 5 个,防越积越多。
        # find -print0 + xargs -0:路径含空格也不怕(旧 ls|xargs 写法
        # 未加引号,遇空格路径会拆错);按 mtime 倒序,跳过前 5 个再删。
        find "${PANEL_DIR}".bak-* -maxdepth 0 -type d -printf '%T@ %p\0' 2>/dev/null \
            | sort -z -k1,1nr | cut -z -d' ' -f2- | tail -z -n +6 \
            | xargs -0 -r rm -rf --
    fi
    if [ "$PANEL_MODE" = "source" ]; then
        cp "$SCRIPT_DIR/panel.py" "$SCRIPT_DIR/setup_auth.py" "$PANEL_DIR/"
    fi
    rm -rf "$PANEL_DIR/static"
    cp -r "$SCRIPT_DIR/static" "$PANEL_DIR/"
fi
# L13:复制后统一权限:文件 644、目录 755,只有 panel.py 需要执行位。
find "$PANEL_DIR" -type d -exec chmod 755 {} +
find "$PANEL_DIR" -type f -exec chmod 644 {} +
if [ "$PANEL_MODE" = "source" ]; then
    chmod +x "$PANEL_DIR/panel.py"
    python3 -m py_compile "$PANEL_DIR/panel.py" "$PANEL_DIR/setup_auth.py"
fi

echo "[2/6] 建面板账号(只存哈希)…"
# 账号文件在 /root/.local/share/resifive/panel-auth.json(600)。
# 已存在就不覆盖,密码只在第一次生成时打印一次。
if [ "$PANEL_MODE" = "binary" ]; then
    RF_STATE_DIR=/root/.local/share/resifive "$PANEL_BINARY" --setup-auth
else
    python3 "$PANEL_DIR/setup_auth.py"
fi
# 同步网页安全记录的域名/HTTPS 端口(保留 config.json 其他字段);
# 面板里改端口后也写同一字段,防火墙脚本据此放行新端口。
PANEL_DOMAIN="$PANEL_DOMAIN" PANEL_HTTPS_PORT="$PANEL_HTTPS_PORT" python3 - <<'PYEOF'
import json, os
state = "/root/.local/share/resifive"
os.makedirs(state, exist_ok=True)
path = os.path.join(state, "config.json")
try:
    with open(path) as f:
        cfg = json.load(f)
    if not isinstance(cfg, dict):
        cfg = {}
except (OSError, ValueError):
    cfg = {}
cfg["panel_domain"] = os.environ["PANEL_DOMAIN"] + ":" + os.environ["PANEL_HTTPS_PORT"]
cfg["panel_https_port"] = int(os.environ["PANEL_HTTPS_PORT"])
tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
os.replace(tmp, path)
PYEOF

echo "[3/6] 写 systemd 服务 resifive-panel…"
if [ "$PANEL_MODE" = "binary" ]; then
    PANEL_EXEC="${PANEL_BINARY}"
else
    PANEL_EXEC="/usr/bin/python3 ${PANEL_DIR}/panel.py"
fi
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
Environment=RF_STATIC_DIR=${PANEL_DIR}/static
Environment=RF_INSTALL_SH=/opt/resifive/install.sh
ExecStart=${PANEL_EXEC}
Restart=on-failure
RestartSec=5
# M15:systemd 加固。ProtectSystem=strict 会把整个文件系统挂成只读,
# 面板要写状态(/root/.local/share/resifive)与自有目录才加
# ReadWritePaths 放行这两处;PrivateTmp 给独立 /tmp。
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/root/.local/share/resifive /opt/resifive/panel /etc/nginx/conf.d
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable resifive-panel

echo "[4/6] 写 nginx 反代配置(只加面板这一份,不动别的)…"
cat > "$NGINX_CONF" <<EOF
# ResiFive 面板反代(由 install-panel.sh 生成)
# 只监听本地域名,面板本身只绑 127.0.0.1:${PANEL_PORT}
server {
    listen 80;
    server_name ${PANEL_DOMAIN};
    return 301 https://\$host:${PANEL_HTTPS_PORT}\$request_uri;
}
server {
    listen ${PANEL_HTTPS_PORT} ssl;
    server_name ${PANEL_DOMAIN};
    ssl_certificate ${CERT_FILE};
    ssl_certificate_key ${KEY_FILE};
    ssl_protocols TLSv1.2 TLSv1.3;
    # M10(nginx 部分):只在 443 server 块加 HSTS。
    add_header Strict-Transport-Security "max-age=31536000" always;
    # 备份导入 body 可达约 14MB(base64 的 10MiB 备份),普通接口
    # 仍由面板 _read_json() 的 64KB 上限管;nginx 这里给 16m。
    client_max_body_size 16m;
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

echo "[5/6] 启动面板…"
systemctl restart resifive-panel
sleep 2
if systemctl is-active --quiet resifive-panel; then
    echo "面板已启动: https://${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}/ (用户名见上,密码只打印过一次)"
else
    echo "面板没起来,看日志: journalctl -u resifive-panel -n 50"
    exit 1
fi

echo "[6/6] 部署证书续期(每天 03:30)…"
# M15 备注:原来续期 cron 已删、证书到 2027-03-10,到期后面板 HTTPS 会断。
# 现把仓库里的 panel/cert-renew.sh 装到 /usr/local/bin/resifive-cert-renew.sh
# (卸载脚本 H14 按同一路径删),每天 03:30 跑一次;脚本内有 30 天有效期
# 检查,没到续期时间直接退出,不会每天重签。
if [ -f "$SCRIPT_DIR/cert-renew.sh" ]; then
    cp "$SCRIPT_DIR/cert-renew.sh" /usr/local/bin/resifive-cert-renew.sh
    chmod 755 /usr/local/bin/resifive-cert-renew.sh
    echo "  续期脚本已装: /usr/local/bin/resifive-cert-renew.sh"
elif [ -f /usr/local/bin/resifive-cert-renew.sh ]; then
    echo "  续期脚本已在 /usr/local/bin,沿用旧版(仓库里找不到 cert-renew.sh)"
else
    echo "  警告:找不到 cert-renew.sh,续期未部署,证书到期前须手工续期!"
fi
if [ -f /usr/local/bin/resifive-cert-renew.sh ]; then
    cat > /etc/cron.d/resifive-cert-renew <<EOF
# ResiFive 面板证书续期(由 install-panel.sh 生成,卸载时整文件删除)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
30 3 * * * root PANEL_DOMAIN=${PANEL_DOMAIN} /usr/local/bin/resifive-cert-renew.sh >> /var/log/resifive-cert-renew.log 2>&1
EOF
    chmod 644 /etc/cron.d/resifive-cert-renew
    echo "  续期 cron: /etc/cron.d/resifive-cert-renew (每天 03:30)"
fi
echo
echo "证书续期:每天 03:30 由 /usr/local/bin/resifive-cert-renew.sh 检查,"
echo "30 天内到期才重签(standalone 占 80 端口,显式 --server letsencrypt),"
echo "成功后 reload nginx + sing-box;日志见 /var/log/resifive-cert-renew.log。"
