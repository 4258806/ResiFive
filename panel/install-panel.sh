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
#      证书:新装自动申请 Let's Encrypt(ECC,standalone HTTP-01),
#      落 /var/lib/resifive-acme/<域名>_ecc/;已有证书沿用
#      (新路径优先,旧 /var/lib/aimilivpn-acme/<域名>_ecc/ 兼容)。
#      前提:域名 A/AAAA 记录已解析到本机公网 IP,80 端口可达。
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑。

set -euo pipefail

PANEL_DIR="/opt/resifive/panel"
PANEL_BINARY="/opt/resifive/lib/panel/resifive-panel"
SCRIPT_DIR_EARLY="$(cd "$(dirname "$0")" && pwd)"
# PANEL_MODE 曾一变量两用(binary/source 与 domain/ip 互相
# 覆盖,IP+二进制时守卫失效、config/cron 写错)。现拆两个变量:
# PANEL_PKG_MODE=程序形态 binary|source(本机探测);
# PANEL_HOST_MODE=主机形态 domain|ip(环境变量 PANEL_MODE/PANEL_HOST_MODE
# 传入,保留并校验;没传按 PANEL_DOMAIN 形态推断)。
if [ -x "$PANEL_BINARY" ]; then
    PANEL_PKG_MODE="binary"
elif [ -f "$SCRIPT_DIR_EARLY/panel.py" ]; then
    PANEL_PKG_MODE="source"
else
    PANEL_PKG_MODE=""
fi
PANEL_HOST_MODE="${PANEL_HOST_MODE:-${PANEL_MODE:-}}"
PANEL_PORT="${PANEL_PORT:-18081}"
PANEL_HTTPS_PORT=9527  # 面板端口锁定,不可改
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
    *) echo "PANEL_DOMAIN 须是完整域名或公网 IP(含点): $PANEL_DOMAIN"; exit 1 ;;
esac
# v0.3.13:IP 安装——PANEL_DOMAIN 是 IPv4 时走 LE IP 短期证书
# (shortlived profile,160 小时);域名安装保持现状。
# 环境变量传入的 host mode 先枚举校验,再与 PANEL_DOMAIN 形态核对:
# 传了就保留(不被程序形态覆盖),对不上形态直接报错,不装一半才发现。
case "$PANEL_HOST_MODE" in
    ""|domain|ip) ;;
    *) echo "错误:PANEL_MODE 只认 domain/ip: $PANEL_HOST_MODE"; exit 1 ;;
esac
# 工具缺失先说清:下面 IP 公网校验/解析检查要用 python3/curl/ss,
# 缺了会误报成"IP 不合法/解析失败"。能 apt 补就补最小依赖。
_missing_tools=""
for _t in python3 curl ss; do
    command -v "$_t" >/dev/null 2>&1 || _missing_tools="$_missing_tools $_t"
done
if [ -n "$_missing_tools" ]; then
    echo "工具缺失:$_missing_tools,尝试 apt 补最小依赖(python3/curl/iproute2)…"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -qq && apt-get install -y -qq python3 curl iproute2 \
            || { echo "错误:工具缺失且 apt 补装失败:$_missing_tools,请手工装好再重跑"; exit 1; }
    else
        echo "错误:工具缺失:$_missing_tools,且没有 apt-get,请手工装好再重跑"
        exit 1
    fi
    for _t in python3 curl ss; do
        command -v "$_t" >/dev/null 2>&1 \
            || { echo "错误:工具仍缺失: $_t,装好再重跑"; exit 1; }
    done
fi
if printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
    if [ "$PANEL_HOST_MODE" = "domain" ]; then
        echo "错误:PANEL_MODE=domain 但 PANEL_DOMAIN 是 IP: $PANEL_DOMAIN"
        exit 1
    fi
    PANEL_HOST_MODE="ip"
    python3 -c "import ipaddress,sys; ip=ipaddress.ip_address(sys.argv[1]); sys.exit(0 if ip.is_global else 1)" "$PANEL_DOMAIN" \
        || { echo "错误:IP 安装须用公网 IPv4: $PANEL_DOMAIN"; exit 1; }
else
    if [ "$PANEL_HOST_MODE" = "ip" ]; then
        echo "错误:PANEL_MODE=ip 但 PANEL_DOMAIN 不是 IPv4: $PANEL_DOMAIN"
        exit 1
    fi
    PANEL_HOST_MODE="domain"
fi
echo "安装方式: $PANEL_HOST_MODE ($PANEL_DOMAIN)"
if [ "${#PANEL_DOMAIN}" -gt 249 ]; then
    echo "PANEL_DOMAIN 太长(>249,证书目录名含 _ecc 后缀): $PANEL_DOMAIN"; exit 1
fi
case "$PANEL_PORT" in
    ''|*[!0-9]*) echo "PANEL_PORT 须是纯数字: $PANEL_PORT"; exit 1 ;;
esac
if [ "$PANEL_PORT" -lt 1 ] || [ "$PANEL_PORT" -gt 65535 ]; then
    echo "PANEL_PORT 须在 1-65535 之间: $PANEL_PORT"; exit 1
fi
if [ -z "$PANEL_PKG_MODE" ]; then
    echo "找不到面板程序:先跑 install.sh 装二进制,或在源码 panel/ 目录里跑本脚本"
    exit 1
fi
echo "面板程序模式: $PANEL_PKG_MODE"
# nginx:新用户机器可能没装,面板反代必需,没有就装上。
if ! command -v nginx >/dev/null 2>&1; then
    echo "装 nginx(面板反代必需)…"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -qq && apt-get install -y -qq nginx \
            || { echo "错误:nginx 安装失败,手工装好再重跑"; exit 1; }
    else
        echo "错误:没装 nginx 且没有 apt-get,请手工装好再重跑"
        exit 1
    fi
fi
systemctl enable nginx >/dev/null 2>&1 || true

# 证书:新路径优先,旧路径(aimilivpn-acme)已有完整证书则沿用;
# 两处都没有就自动申请(v0.3.5,新用户换新域名不再卡在这一步)。
# M15/L13:私钥文件名固定为 <域名>.key,不再 glob 取首个(多证书时取
# 哪个不确定);续期脚本(--install-cert)也写同一个固定名,两边一致。
NEW_CERT_DIR="/var/lib/resifive-acme/${PANEL_DOMAIN}_ecc"
OLD_CERT_DIR="/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc"
CERT_DIR=""
for _d in "$NEW_CERT_DIR" "$OLD_CERT_DIR"; do
    if [ -f "${_d}/fullchain.cer" ] && [ -f "${_d}/${PANEL_DOMAIN}.key" ]; then
        CERT_DIR="$_d"
        break
    fi
done

# 自动申请证书:装 acme.sh(如缺)+ standalone HTTP-01(临时占 80,
# --server letsencrypt,ECC ec-384),落新目录。域名没解析到本机时
# 先给清楚中文报错,不让用户对着 acme.sh 英文日志猜。
issue_panel_cert() {
    echo "本机还没有 ${PANEL_DOMAIN} 的证书,自动申请 Let's Encrypt…"
    # 1) 解析检查:域名须解析到本机公网 IP(HTTP-01 验证走 80 端口);
    # IP 安装跳过解析,改为核对该 IP 就是本机公网 IP。
    if [ "$PANEL_HOST_MODE" = "ip" ]; then
        _public=""
        for _u in "https://api.ipify.org" "https://ifconfig.me/ip" \
                  "https://icanhazip.com"; do
            _public="$(curl -4 -fsS --max-time 8 "$_u" 2>/dev/null | tr -d '[:space:]' || true)"
            case "$_public" in *.*.*.*) break ;; *) _public="" ;; esac
        done
        if [ -n "$_public" ] && [ "$_public" != "$PANEL_DOMAIN" ]; then
            echo "错误:IP 安装填的是 ${PANEL_DOMAIN},但本机公网 IP 是 ${_public}。"
            echo "IP 证书只能签给本机公网 IP,请改对再重跑;不降级自签冒充。"
            exit 1
        fi
        [ -z "$_public" ] && echo "警告:查不到本机公网 IP,跳过核对(HTTP-01 会真验)"
    fi
    _resolved="$(python3 - "$PANEL_DOMAIN" <<'PYEOF' 2>/dev/null || true
import socket, sys
try:
    infos = socket.getaddrinfo(sys.argv[1], 80, proto=socket.IPPROTO_TCP)
except OSError:
    infos = []
print(" ".join(sorted({i[4][0] for i in infos})))
PYEOF
)"
    if [ "$PANEL_HOST_MODE" != "ip" ] && [ -z "$_resolved" ]; then
        echo "错误:域名 ${PANEL_DOMAIN} 解析不到任何 IP。"
        echo "请先在域名服务商处加 A 记录:${PANEL_DOMAIN} -> 本机公网 IP,"
        echo "等解析生效(几分钟)再重跑本脚本。"
        exit 1
    fi
    _public=""
    if [ "$PANEL_HOST_MODE" != "ip" ]; then
    for _u in "https://api.ipify.org" "https://ifconfig.me/ip" \
              "https://icanhazip.com"; do
        _public="$(curl -4 -fsS --max-time 8 "$_u" 2>/dev/null | tr -d '[:space:]' || true)"
        case "$_public" in
            *.*.*.*) break ;;
            *) _public="" ;;
        esac
    done
    fi
    if [ "$PANEL_HOST_MODE" != "ip" ] && [ -n "$_public" ]; then
        case " ${_resolved} " in
            *" ${_public} "*) ;;
            *)
                echo "错误:域名 ${PANEL_DOMAIN} 解析到 ${_resolved},"
                echo "但本机公网 IP 是 ${_public},没指向本机。"
                echo "请把 A 记录改成 ${_public},等解析生效再重跑;"
                echo "若用了 Cloudflare 代理(橙色云),请改成仅 DNS(灰色云)。"
                exit 1
                ;;
        esac
    elif [ "$PANEL_HOST_MODE" != "ip" ]; then
        echo "警告:查不到本机公网 IP,跳过解析指向检查(域名解析到 ${_resolved})"
    fi
    # 2) 依赖:socat(acme.sh standalone 必需)+ curl/openssl
    if ! command -v socat >/dev/null 2>&1 \
        || ! command -v curl >/dev/null 2>&1 \
        || ! command -v openssl >/dev/null 2>&1; then
        echo "装证书申请依赖(socat/curl/openssl)…"
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -qq && apt-get install -y -qq \
                socat curl openssl ca-certificates \
                || { echo "错误:依赖安装失败,手工装:socat curl openssl"; exit 1; }
        else
            echo "错误:缺 socat/curl/openssl 且没有 apt-get,请手工装好再重跑"
            exit 1
        fi
    fi
    # 3) acme.sh:没有就装到 ~/.acme.sh(关自带 cron,续期归 cert-renew)
    ACME_SH="${HOME}/.acme.sh/acme.sh"
    if [ ! -x "$ACME_SH" ]; then
        echo "装 acme.sh…"
        _acme_tmp="$(mktemp -d)"
        if ! git clone --depth 1 https://github.com/acmesh-official/acme.sh.git \
                "$_acme_tmp/acme.sh" >/dev/null 2>&1; then
            # 没 git 时退回官方一键脚本
            if ! curl -fsSL https://get.acme.sh | sh -s -- --no-cron --no-profile \
                    >/dev/null 2>&1; then
                rm -rf "$_acme_tmp"
                echo "错误:acme.sh 安装失败(网络?),手工装好 ~/.acme.sh 再重跑"
                exit 1
            fi
        else
            (cd "$_acme_tmp/acme.sh" && ./acme.sh --install \
                --home "${HOME}/.acme.sh" --no-cron --no-profile \
                >/dev/null 2>&1) \
                || { rm -rf "$_acme_tmp"; echo "错误:acme.sh 安装失败"; exit 1; }
        fi
        rm -rf "$_acme_tmp"
    fi
    if [ ! -x "$ACME_SH" ]; then
        echo "错误:找不到 acme.sh: $ACME_SH"
        exit 1
    fi
    # 4) standalone 占 80:nginx 在跑先停(装完面板流程会 reload/启动),
    #    别的进程占 80 直接报错说清;防火墙 DROP 时临时放行 80 并收回。
    _nginx_was_running=0
    if systemctl is-active --quiet nginx 2>/dev/null; then
        _nginx_was_running=1
        systemctl stop nginx
    fi
    _port80_owner="$(ss -ltnp 2>/dev/null | grep ':80 ' || true)"
    if [ -n "$_port80_owner" ]; then
        [ "$_nginx_was_running" = 1 ] && systemctl start nginx 2>/dev/null || true
        echo "错误:80 端口被占用,standalone 验证用不了:"
        echo "  $_port80_owner"
        echo "停掉占用 80 的程序再重跑(面板装好后 80 只做跳转)。"
        exit 1
    fi
    _http_opened=0
    if iptables -S INPUT 2>/dev/null | grep -q "^-P INPUT DROP"; then
        if iptables -I INPUT -p tcp --dport 80 -m comment \
                --comment "resifive-cert-issue-80" -j ACCEPT 2>/dev/null; then
            _http_opened=1
        fi
    fi
    mkdir -p "$NEW_CERT_DIR"
    chmod 755 "/var/lib/resifive-acme" "$NEW_CERT_DIR"
    echo "申请证书(standalone HTTP-01,临时占 80 端口)…"
    _issue_rc=0
    if [ "$PANEL_HOST_MODE" = "ip" ]; then
        # LE IP 证书:shortlived profile(160 小时),--days 3
        # 到期前续期;http-01 占 80。失败如实报错,不降级自签。
        "$ACME_SH" --issue --standalone -d "$PANEL_DOMAIN" \
            --server letsencrypt --keylength ec-384 \
            --certificate-profile shortlived --days 3 || _issue_rc=$?
    else
        "$ACME_SH" --issue --standalone -d "$PANEL_DOMAIN" \
            --server letsencrypt --keylength ec-384 || _issue_rc=$?
    fi
    # acme.sh 已有未过期证书时 --issue 返回 2(跳过),照样 install-cert
    if [ "$_issue_rc" -ne 0 ] \
        && [ ! -f "${HOME}/.acme.sh/${PANEL_DOMAIN}_ecc/fullchain.cer" ]; then
        [ "$_http_opened" = 1 ] && iptables -D INPUT -p tcp --dport 80 \
            -m comment --comment "resifive-cert-issue-80" -j ACCEPT \
            2>/dev/null || true
        [ "$_nginx_was_running" = 1 ] && systemctl start nginx 2>/dev/null || true
        echo "错误:证书申请失败。常见原因:域名没解析到本机、80 端口"
        echo "被云厂商安全组/防火墙挡住、或 Let's Encrypt 频率限制。"
        echo "确认 ${PANEL_DOMAIN} 解析到本机且 80 可达后重跑本脚本。"
        exit 1
    fi
    "$ACME_SH" --install-cert -d "$PANEL_DOMAIN" --ecc \
        --fullchain-file "${NEW_CERT_DIR}/fullchain.cer" \
        --key-file "${NEW_CERT_DIR}/${PANEL_DOMAIN}.key" \
        || { echo "错误:证书安装到 ${NEW_CERT_DIR} 失败"; exit 1; }
    chmod 600 "${NEW_CERT_DIR}/${PANEL_DOMAIN}.key"
    [ "$_http_opened" = 1 ] && iptables -D INPUT -p tcp --dport 80 \
        -m comment --comment "resifive-cert-issue-80" -j ACCEPT \
        2>/dev/null || true
    # nginx 若刚停过,后面写配置段会 nginx -t + reload;reload 对停着的
    # nginx 无效,这里先起回来,保证后续流程与旧行为一致。
    [ "$_nginx_was_running" = 1 ] && systemctl start nginx 2>/dev/null || true
    CERT_DIR="$NEW_CERT_DIR"
    echo "证书已申请: ${CERT_DIR}/fullchain.cer"
}

# IP 短期证书只有 160 小时:已有证书剩余不足 4 天就重签,不沿用快过期的
if [ "$PANEL_HOST_MODE" = "ip" ] && [ -n "$CERT_DIR" ] \
    && ! openssl x509 -in "${CERT_DIR}/fullchain.cer" -checkend 345600 -noout 2>/dev/null; then
    echo "已有 IP 证书剩余不足 4 天,重新申请 shortlived 证书…"
    CERT_DIR=""
fi
if [ -z "$CERT_DIR" ]; then
    issue_panel_cert
fi
# IP 安装真验 SAN 含该 IP,签错/自签冒充直接失败
if [ "$PANEL_HOST_MODE" = "ip" ]; then
    if ! openssl x509 -in "${CERT_DIR}/fullchain.cer" -noout -ext subjectAltName 2>/dev/null | grep -q "$PANEL_DOMAIN"; then
        echo "错误:证书 SAN 里没有 IP ${PANEL_DOMAIN},不是合格的 IP 证书,退出(不降级自签)"
        exit 1
    fi
    echo "IP 证书 SAN 已核对含 ${PANEL_DOMAIN}(shortlived,160 小时,自动续期)"
fi
CERT_FILE="${CERT_DIR}/fullchain.cer"
KEY_FILE="${CERT_DIR}/${PANEL_DOMAIN}.key"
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
echo "证书: $CERT_FILE / $KEY_FILE"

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
    if [ "$PANEL_PKG_MODE" = "source" ]; then
        cp "$SCRIPT_DIR/panel.py" "$SCRIPT_DIR/setup_auth.py" "$PANEL_DIR/"
    fi
    rm -rf "$PANEL_DIR/static"
    cp -r "$SCRIPT_DIR/static" "$PANEL_DIR/"
fi
# L13:复制后统一权限:文件 644、目录 755,只有 panel.py 需要执行位。
find "$PANEL_DIR" -type d -exec chmod 755 {} +
find "$PANEL_DIR" -type f -exec chmod 644 {} +
if [ "$PANEL_PKG_MODE" = "source" ]; then
    chmod +x "$PANEL_DIR/panel.py"
    python3 -m py_compile "$PANEL_DIR/panel.py" "$PANEL_DIR/setup_auth.py"
fi

echo "[2/6] 建面板账号(只存哈希)…"
# 账号文件在 /root/.local/share/resifive/panel-auth.json(600)。
# 已存在就不覆盖,密码只在第一次生成时打印一次。
if [ "$PANEL_PKG_MODE" = "binary" ]; then
    RF_STATE_DIR=/root/.local/share/resifive "$PANEL_BINARY" --setup-auth
else
    python3 "$PANEL_DIR/setup_auth.py"
fi
# 同步网页安全记录的域名/HTTPS 端口(保留 config.json 其他字段);
# 面板里改端口后也写同一字段,防火墙脚本据此放行新端口。
PANEL_DOMAIN="$PANEL_DOMAIN" PANEL_HOST_MODE="$PANEL_HOST_MODE" PANEL_HTTPS_PORT="$PANEL_HTTPS_PORT" python3 - <<'PYEOF'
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
cfg["panel_mode"] = os.environ.get("PANEL_HOST_MODE", "domain")
tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
os.replace(tmp, path)
PYEOF

echo "[3/6] 写 systemd 服务 resifive-panel…"
if [ "$PANEL_PKG_MODE" = "binary" ]; then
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
# ReadWritePaths 放行状态/面板/nginx 与五合一配置(/etc/s-box,
# 不放行面板内 apply 写 sb.json 会失败、出口切不过去,v0.3.10);
# PrivateTmp 给独立 /tmp。
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/root/.local/share/resifive /opt/resifive /etc/nginx/conf.d /etc/s-box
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
    # access_log 关:订阅 token/登录后缀在 URL 里,进日志即泄露
    access_log off;
    return 301 https://\$host:${PANEL_HTTPS_PORT}\$request_uri;
}
server {
    listen ${PANEL_HTTPS_PORT} ssl;
    server_name ${PANEL_DOMAIN};
    ssl_certificate ${CERT_FILE};
    ssl_certificate_key ${KEY_FILE};
    ssl_protocols TLSv1.2 TLSv1.3;
    access_log off;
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
# nginx 可能没在跑(新装/刚签证书停过):reload 失败就直接启动
systemctl reload nginx 2>/dev/null || systemctl restart nginx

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
    # 每天检查:域名证书 30 天内才续;IP 短期证书只有 160 小时,
    # 每 3 天查一次太稀(错过一轮就过期),改每天查、剩余<4 天重签。
    cat > /etc/cron.d/resifive-cert-renew <<EOF
# ResiFive 面板证书续期(由 install-panel.sh 生成,卸载时整文件删除)
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
30 3 * * * root PANEL_DOMAIN=${PANEL_DOMAIN} PANEL_MODE=${PANEL_HOST_MODE} /usr/local/bin/resifive-cert-renew.sh >> /var/log/resifive-cert-renew.log 2>&1
EOF
    chmod 644 /etc/cron.d/resifive-cert-renew
    echo "  续期 cron: /etc/cron.d/resifive-cert-renew (每天 03:30)"
fi
echo
if [ "$PANEL_HOST_MODE" = "ip" ]; then
    echo "证书续期(IP 短期证书,160 小时):每天 03:30 由"
    echo "/usr/local/bin/resifive-cert-renew.sh 检查,剩余不足 4 天就重签"
    echo "(standalone 占 80 端口,显式 --server letsencrypt),成功后"
    echo "reload nginx + sing-box;日志见 /var/log/resifive-cert-renew.log。"
    echo "注意:80 端口须长期可达,续期失败证书 160 小时后过期、面板打不开。"
else
    echo "证书续期:每天 03:30 由 /usr/local/bin/resifive-cert-renew.sh 检查,"
    echo "30 天内到期才重签(standalone 占 80 端口,显式 --server letsencrypt),"
    echo "成功后 reload nginx + sing-box;日志见 /var/log/resifive-cert-renew.log。"
fi
