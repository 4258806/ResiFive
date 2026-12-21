#!/usr/bin/env bash
# ResiFive 面板一键升级的独立 updater(v0.3.11;v0.3.20 起
# 分步真实进度上报:检测版本->下载(真百分比)->校验 SHA256->
# 安装->重启服务->等待恢复->节点连接检查->订阅检查)。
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
CURRENT_STAGE="checking"
NODE_OK="null"; NODE_DETAIL=""
SUB_OK="null"; SUB_DETAIL=""
# status <stage> <msg> [percent] [detail]
# percent 空=未知(前端不显示假百分比);detail 是该步右侧小字。
# checks 随每次上报带上,前端在 done 后仍能显示节点/订阅
# 检查的真实结果(警告态不被打勾掩盖)。
status() {
    local _stage="$1" _msg="$2" _pct="${3:-}" _detail="${4:-}"
    local _tmp="$STATUS_FILE.tmp.$$"
    [ "$_stage" != "failed" ] && [ "$_stage" != "done" ] \
        && CURRENT_STAGE="$_stage"
    _msg="$(printf '%s' "$_msg" | tr -d '"\\' | tr '\n\r\t' '   ')"
    _detail="$(printf '%s' "$_detail" | tr -d '"\\' | tr '\n\r\t' '   ')"
    local _nd _sd
    _nd="$(printf '%s' "$NODE_DETAIL" | tr -d '"\\')"
    _sd="$(printf '%s' "$SUB_DETAIL" | tr -d '"\\')"
    case "$_pct" in ''|*[!0-9]*) _pct="null" ;; esac
    if [ "$_pct" != "null" ] && [ "$_pct" -gt 100 ]; then _pct=100; fi
    printf '{"stage":"%s","msg":"%s","version":"%s","at":%s,"percent":%s,"detail":"%s","failed_stage":"%s","checks":{"node":{"ok":%s,"detail":"%s"},"subscription":{"ok":%s,"detail":"%s"}}}\n' \
        "$_stage" "$_msg" "$VERSION" "$(date +%s)" "$_pct" "$_detail" \
        "$([ "$_stage" = "failed" ] && printf '%s' "$CURRENT_STAGE")" \
        "$NODE_OK" "$_nd" "$SUB_OK" "$_sd" > "$_tmp" \
        && chmod 600 "$_tmp" && mv "$_tmp" "$STATUS_FILE"
}
fail() { status failed "$1"; echo "升级失败:$1" >&2; exit 1; }

# 拿锁前不写状态文件:并发的第二个 updater 若写 checking/
# failed,会把正在跑的升级进度覆盖掉。面板侧已先写 checking。
case "$VERSION" in
    ''|*[!0-9.]*|.*|*.|*..*)
        echo "升级失败:版本号格式不对" >&2; exit 1 ;;
esac
[ "$(printf '%s' "$VERSION" | tr -cd '.' | wc -c)" = 2 ] \
    || { echo "升级失败:版本号格式不对" >&2; exit 1; }

# 单实例锁:重复点升级不并发跑
exec 9>/run/resifive-updater.lock
flock -n 9 || { echo "升级失败:已有升级在进行" >&2; exit 1; }
status checking "确认目标版本 v${VERSION}" "" "目标 v${VERSION}"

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

# 真百分比下载:先 HEAD 拿最终 Content-Length(重定向链取
# 最后一个),后台 curl 时轮询已落盘字节数上报;拿不到总
# 大小就只报已下载 MB,不编百分比。curl --retry 重下时
# 文件截断,百分比如实回退。
download_with_progress() {  # <url> <dest> <msg>
    local _url="$1" _dest="$2" _msg="$3" _total="" _pid _size _pct
    _total="$(curl --proto '=https' --proto-redir '=https' \
        -fsSI --max-time 30 "$_url" 2>/dev/null | tr -d '\r' \
        | awk 'tolower($1)=="content-length:" {v=$2} END {print v}')"
    case "$_total" in ''|*[!0-9]*|0) _total="" ;; esac
    status downloading "$_msg" "" "连接中…"
    curl --proto '=https' --proto-redir '=https' \
        -fsSL --retry 3 --retry-delay 2 --max-time 300 \
        -o "$_dest" "$_url" &
    _pid=$!
    while kill -0 "$_pid" 2>/dev/null; do
        _size="$(stat -c %s "$_dest" 2>/dev/null || echo 0)"
        if [ -n "$_total" ]; then
            _pct=$(( _size * 100 / _total ))
            status downloading "$_msg" "$_pct" \
                "$(awk -v a="$_size" -v b="$_total" \
                    'BEGIN {printf "%.1f / %.1f MB", a/1048576, b/1048576}')"
        else
            status downloading "$_msg" "" \
                "$(awk -v a="$_size" \
                    'BEGIN {printf "已下载 %.1f MB", a/1048576}')"
        fi
        sleep 1
    done
    wait "$_pid"
}
download_with_progress "$URL" "$TMPD/$PKG" "下载 v${VERSION}" \
    || fail "下载失败"
status downloading "下载校验文件" 100 "更新包下载完成"
curl --proto '=https' --proto-redir '=https' \
    -fsSL --retry 3 --retry-delay 2 --max-time 60 \
    -o "$TMPD/$PKG.sha256" "${URL}.sha256" \
    || fail "校验文件下载失败,拒绝无校验升级"
status verifying "校验 SHA256" "" "SHA256…"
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

status installing "备份旧版并组装新版" "" "SHA256 一致,组装中…"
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

status installing "停面板并原子替换新版" "" "替换程序…"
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

status restarting "重写服务文件并重启面板" "" "重启中…"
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
# 等待恢复:真轮询服务状态+登录页可达,最多约 60 秒;
# 不是睡固定秒数假装等过。
status waiting "等待面板恢复" "" "等待面板响应…"
_waited=0
_panel_ok=0
while [ "$_waited" -lt 60 ]; do
    if systemctl is-active --quiet resifive-panel; then
        if [ -n "$DOMAIN" ]; then
            CODE="$(curl --proto '=https' --proto-redir '=https' \
                -k -s -o /dev/null -w '%{http_code}' --max-time 8 \
                --resolve "${DOMAIN}:9527:127.0.0.1" \
                "https://${DOMAIN}:9527/" 2>/dev/null || true)"
            case "$CODE" in 200|302) _panel_ok=1 ;; esac
        else
            CODE="$(curl -s -o /dev/null -w '%{http_code}' \
                --max-time 5 "http://127.0.0.1:18081/" \
                2>/dev/null || true)"
            case "$CODE" in ''|000) ;; *) _panel_ok=1 ;; esac
        fi
    fi
    [ "$_panel_ok" = 1 ] && break
    sleep 2
    _waited=$((_waited + 2))
    status waiting "等待面板恢复" "" "已等 ${_waited} 秒…"
done
if [ "$_panel_ok" != 1 ]; then
    rollback
    fail "新版面板没起来或登录页不可达,已回滚旧版"
fi
# v0.3.15:隧道未连但出口还指已死自有隧道时恢复直连(五协议 -1 自愈)
WARN_NOTE=""
if ! "$RESIFIVE_DIR/lib/rf/rf" heal-exit >>"$STATE_DIR/update.log" 2>&1; then
    WARN_NOTE="${WARN_NOTE};出口恢复直连失败,请 SSH 跑 rf heal-exit"
fi
# 节点连接检查:真查 sing-box 服务与五合一入站端口监听数。
# 不通只警告不回滚(升级本身已成功,节点问题单独修)。
status node-check "检查五合一节点" "" "检查中…"
_node_out="$(python3 - <<'PYEOF' 2>/dev/null
import json, subprocess
try:
    cfg = json.load(open("/etc/s-box/sb.json"))
    ports = [int(i["listen_port"]) for i in cfg.get("inbounds", [])
             if isinstance(i, dict) and i.get("listen_port")]
except Exception:
    ports = []
active = subprocess.run(["systemctl", "is-active", "--quiet",
                         "sing-box"]).returncode == 0
listening = set()
try:
    out = subprocess.run(["ss", "-H", "-lntu"], capture_output=True,
                         text=True, timeout=10).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 5 and ":" in parts[4]:
            try:
                listening.add(int(parts[4].rsplit(":", 1)[1]))
            except ValueError:
                pass
except Exception:
    pass
hit = sum(1 for p in ports if p in listening)
if active and ports and hit == len(ports):
    print(f"true|五合一 {hit}/{len(ports)} 端口在听")
elif not ports:
    print("false|未找到五合一配置")
elif not active:
    print("false|五合一服务未运行")
else:
    print(f"false|五合一 {hit}/{len(ports)} 端口在听")
PYEOF
)"
NODE_OK="${_node_out%%|*}"
NODE_DETAIL="${_node_out#*|}"
case "$NODE_OK" in true|false) ;; *) NODE_OK="false"; NODE_DETAIL="节点检查没跑成" ;; esac
[ "$NODE_OK" = "true" ] || WARN_NOTE="${WARN_NOTE};节点检查:${NODE_DETAIL}"
# v0.3.13:升级后用新版重写订阅(节点主机改面板域名,
# 旧订阅写 VPS IP 证书校验必失败);失败不回滚程序,如实提示。
status subscription-check "重写并检查订阅" "" "检查中…"
if "$RESIFIVE_DIR/lib/rf/rf" subfix >>"$STATE_DIR/update.log" 2>&1; then
    _links="$(grep -c . "$STATE_DIR/subscription.txt" 2>/dev/null)"; _links="${_links:-0}"
    if [ "$_links" = 5 ]; then
        SUB_OK="true"; SUB_DETAIL="订阅 5 条"
    else
        SUB_OK="false"; SUB_DETAIL="订阅 ${_links}/5 条"
    fi
else
    SUB_OK="false"; SUB_DETAIL="订阅重写失败"
fi
[ "$SUB_OK" = "true" ] \
    || WARN_NOTE="${WARN_NOTE};${SUB_DETAIL},请 SSH 跑 rf subfix"
status done "已升级到 v${VERSION},旧版备份 ${BAK:-无}${WARN_NOTE}" 100 \
    "已升级到 v${VERSION}"
echo "升级完成:v${VERSION}"
