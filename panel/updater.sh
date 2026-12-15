#!/usr/bin/env bash
# ResiFive 面板一键升级的独立 updater(v0.3.11)。
# 由面板经 systemd-run 拉起,脱离面板进程:下载固定 GitHub 仓库
# Release -> SHA256 校验(fail-closed) -> 组装临时目录 -> 停面板
# -> rename 原子换入 -> 重写服务文件(含 /etc/s-box 放行,经新版
# install-panel.sh) -> 重启验活;任一步失败回滚旧目录并恢复服务。
# 只认版本号参数,下载地址写死,不接受任意 URL。
set -uo pipefail

VERSION="${1:-}"
RESIFIVE_DIR="/opt/resifive"
STATE_DIR="/root/.local/share/resifive"
STATUS_FILE="$STATE_DIR/update-status.json"
RELEASE_BASE="https://github.com/4258806/ResiFive/releases/download"

mkdir -p "$STATE_DIR"
status() {  # status <stage> <msg>
    local _tmp="$STATUS_FILE.tmp.$$"
    printf '{"stage":"%s","msg":"%s","version":"%s","at":%s}\n' \
        "$1" "$2" "$VERSION" "$(date +%s)" > "$_tmp" \
        && chmod 600 "$_tmp" && mv "$_tmp" "$STATUS_FILE"
}
fail() { status failed "$1"; echo "升级失败:$1" >&2; exit 1; }

case "$VERSION" in
    ''|*[!0-9.]*|.*|*.|*..*) fail "版本号格式不对" ;;
esac
[ "$(printf '%s' "$VERSION" | tr -cd '.' | wc -c)" = 2 ] \
    || fail "版本号格式不对"

# 单实例锁:重复点升级不并发跑
exec 9>/run/resifive-updater.lock
flock -n 9 || fail "已有升级在进行"

case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) fail "不支持的架构" ;;
esac
PKG="resifive-${VERSION}-linux-${ARCH}.tar.gz"
URL="${RELEASE_BASE}/v${VERSION}/${PKG}"

TMPD="$(mktemp -d)"
NEW=""
BAK=""
cleanup() { rm -rf "$TMPD"; [ -n "$NEW" ] && rm -rf "$NEW"; }
trap cleanup EXIT

status downloading "下载 v${VERSION}"
curl --proto '=https' --proto-redir '=https' \
    -fsSL --retry 3 --retry-delay 2 --max-time 300 \
    -o "$TMPD/$PKG" "$URL" || fail "下载失败"
curl --proto '=https' --proto-redir '=https' \
    -fsSL --retry 3 --retry-delay 2 --max-time 60 \
    -o "$TMPD/$PKG.sha256" "${URL}.sha256" \
    || fail "校验文件下载失败,拒绝无校验升级"
status verifying "校验 SHA256"
EXPECT="$(awk '{print $1}' "$TMPD/$PKG.sha256")"
case "$EXPECT" in
    [0-9a-f]*) [ "${#EXPECT}" = 64 ] || fail "校验文件格式不对" ;;
    *) fail "校验文件格式不对" ;;
esac
echo "${EXPECT}  $TMPD/$PKG" | sha256sum -c - >/dev/null \
    || fail "SHA256 校验失败,拒绝升级"
if tar -tzf "$TMPD/$PKG" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
    fail "包内含不安全路径"
fi
# 只允许普通文件(-)/目录(d):链接(l/h)、设备(c/b)、FIFO(p)
# 等条目 root 解包会建特殊文件/指到包外,一律拒绝。
if tar -tvzf "$TMPD/$PKG" | grep -Eq '^[^d-]'; then
    fail "包内含链接/设备等非普通文件条目"
fi
mkdir -p "$TMPD/stage"
tar -xzf "$TMPD/$PKG" -C "$TMPD/stage" --no-same-owner \
    || fail "解包失败"
for need in lib/rf/rf lib/panel/resifive-panel \
            panel/static/index.html panel/install-panel.sh \
            panel/updater.sh; do
    [ -e "$TMPD/stage/$need" ] || fail "包不完整,缺 $need"
done
if find "$TMPD/stage" -name '*.py' -print | grep -q .; then
    fail "包内含源码,与闭源发布不符"
fi

status backing-up "备份旧版并组装新版"
NEW="$(mktemp -d "${RESIFIVE_DIR}.new-XXXXXX")"
cp -a "$TMPD/stage/." "$NEW/" || fail "组装新版失败"
chmod +x "$NEW/lib/rf/rf" "$NEW/lib/panel/resifive-panel" \
         "$NEW/panel/updater.sh" 2>/dev/null || true
printf 'binary\n' > "$NEW/.install-mode"

# 面板域名从状态配置读(重写服务/nginx 用),读不到就只换程序
DOMAIN="$(python3 - <<'PYEOF' 2>/dev/null
import json
try:
    cfg = json.load(open("/root/.local/share/resifive/config.json"))
    print(str(cfg.get("panel_domain", "")).split(":")[0])
except Exception:
    print("")
PYEOF
)"

rollback() {
    echo "回滚旧版并恢复面板服务" >&2
    systemctl stop resifive-panel 2>/dev/null || true
    if [ -d "$RESIFIVE_DIR" ]; then
        mv "$RESIFIVE_DIR" \
           "${RESIFIVE_DIR}.failed-$(date +%Y%m%d-%H%M%S)-$$-$RANDOM" \
           || true
    fi
    [ -n "$BAK" ] && [ -d "$BAK" ] && mv "$BAK" "$RESIFIVE_DIR"
    ln -sf "$RESIFIVE_DIR/lib/rf/rf" /usr/local/bin/rf
    ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" \
           /usr/local/bin/resifive-panel
    systemctl start resifive-panel 2>/dev/null || true
}

status replacing "停面板并原子替换新版"
systemctl stop resifive-panel 2>/dev/null || true
if [ -d "$RESIFIVE_DIR" ]; then
    BAK="${RESIFIVE_DIR}.bak-$(date +%Y%m%d-%H%M%S)-$$-$RANDOM"
    mv "$RESIFIVE_DIR" "$BAK" || fail "旧版目录挪不开"
fi
if ! mv "$NEW" "$RESIFIVE_DIR"; then
    [ -n "$BAK" ] && mv "$BAK" "$RESIFIVE_DIR"
    systemctl start resifive-panel 2>/dev/null || true
    fail "新版换入失败,已回滚"
fi
NEW=""
ln -sf "$RESIFIVE_DIR/lib/rf/rf" /usr/local/bin/rf
ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" \
       /usr/local/bin/resifive-panel

status restarting "重写服务文件并重启面板"
if [ -n "$DOMAIN" ]; then
    if ! PANEL_DOMAIN="$DOMAIN" PANEL_HTTPS_PORT=9527 \
            bash "$RESIFIVE_DIR/panel/install-panel.sh" \
            >>"$STATE_DIR/update.log" 2>&1; then
        rollback
        fail "新版面板部署失败,已回滚旧版"
    fi
else
    systemctl daemon-reload
    systemctl restart resifive-panel || { rollback; fail "面板重启失败,已回滚"; }
fi
status verifying-live "验活新版面板"
sleep 2
if ! systemctl is-active --quiet resifive-panel; then
    rollback
    fail "新版面板没起来,已回滚旧版"
fi
if [ -n "$DOMAIN" ]; then
    CODE="$(curl --proto '=https' --proto-redir '=https' \
        -k -s -o /dev/null -w '%{http_code}' --max-time 8 \
        --resolve "${DOMAIN}:9527:127.0.0.1" \
        "https://${DOMAIN}:9527/" 2>/dev/null || true)"
    case "$CODE" in
        200|302) ;;
        *) rollback; fail "新版面板登录页不可达(HTTP ${CODE:-无}),已回滚" ;;
    esac
fi
# v0.3.13:升级后用新版重写订阅(节点主机改面板域名,
# 旧订阅写 VPS IP 证书校验必失败);失败不回滚程序,如实提示。
SUBFIX_NOTE=""
if ! "$RESIFIVE_DIR/lib/rf/rf" subfix >>"$STATE_DIR/update.log" 2>&1; then
    SUBFIX_NOTE=";订阅重写失败,请 SSH 跑 rf subfix"
fi
# v0.3.15:隧道未连但出口还指已死自有隧道时恢复直连(五协议 -1 自愈)
if ! "$RESIFIVE_DIR/lib/rf/rf" heal-exit >>"$STATE_DIR/update.log" 2>&1; then
    SUBFIX_NOTE="${SUBFIX_NOTE};出口恢复直连失败,请 SSH 跑 rf heal-exit"
fi
status done "已升级到 v${VERSION},旧版备份 ${BAK:-无}${SUBFIX_NOTE}"
echo "升级完成:v${VERSION}"
