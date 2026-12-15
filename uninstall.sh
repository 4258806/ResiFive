#!/usr/bin/env bash
# ResiFive 卸载脚本 v0.1 (与 install.sh 对应)
# 原则(用户立的规矩):能安装就必须有完整的卸载命令。
# 覆盖 install.sh 与面板装过的所有东西,删完逐项核实,最后打印
# 一张"已清除 / 保留了什么"的清单。
#
# 用法(在目标机上,需 root):
#   bash uninstall.sh                    # 交互式,每一步先问一句
#   bash uninstall.sh --dry-run          # 只打印每一步会做什么,不执行删除
#   bash uninstall.sh --yes              # 不交互确认(仍会打印清单)
#   bash uninstall.sh --purge            # 同时删除 ResiFive 数据
#                                        # (节点积累库、配置、凭证);默认保留
#   bash uninstall.sh --remove-singbox   # 用 sing-box-yg 自带卸载删掉
#                                        # 整个 sing-box;默认只恢复原配置
#   bash uninstall.sh --remove-cert      # 删除 Let's Encrypt 证书
#                                        # (默认保留,删之前会再问一句)
#   bash uninstall.sh --all --yes        # 一键卸载全部(v0.3.11):
#                                        # 面板+数据+账号+五合一 sing-box
#                                        # +证书/acme+隧道/NAT/路由全清,
#                                        # 只保留 nginx 本身等系统共享依赖
#
# 绝不动:Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置。
# Let's Encrypt 证书默认保留(删之前再问一句)。
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑;
#      在 rn-sjc 上只做 --dry-run 演练,不要真跑(会把面板卸掉)。

# 不用 set -e:每一步都要记成功/失败并继续往下走,最后汇总。
set -uo pipefail

RESIFIVE_DIR="/opt/resifive"
RF_BIN="/usr/local/bin/rf"
PANEL_BIN="/usr/local/bin/resifive-panel"
PANEL_DIR="/opt/resifive/panel"
PANEL_SERVICE="resifive-panel"
NGINX_CONF="/etc/nginx/conf.d/resifive-panel.conf"
SOFTETHER_DIR="/usr/libexec/softether/vpnclient"
SB_TARGET="/etc/s-box/sb.json"
SB_BACKUP="/etc/s-box/sb.json.yg-backup"
# H9/B8:五合一安装器固定到已核实的 commit,不再拉 main 最新版。
# commit beb8aa3(2026-12-04,GitHub API 核实,GPG 签名有效),菜单 2=
# 删除卸载(该版 sb.sh 第 4319 行)、菜单 1=一键安装;SHA-256 是
# 2026-12-11 两次独立下载同一 pinned 文件算出的同一值,下载后先验
# 再执行,失败即停。
SB_YG_COMMIT="beb8aa318b3c1d744ac40f7cfe21f0338adb9bc3"
SB_YG_INSTALLER="https://raw.githubusercontent.com/yonggekkk/sing-box-yg/${SB_YG_COMMIT}/sb.sh"
SB_YG_SHA256="cd320dd78be0911ef2aed28f2376a5bc23e0df47b0e7451763ddadf9f2fb11a6"
STATE_DIR="${RF_STATE_DIR:-/root/.local/share/resifive}"
# S2:STATE_DIR 来自环境变量 RF_STATE_DIR,未校验时 rm -rf 可删整机
# (设为 /、/etc、$HOME 即删机)。只放行两个白名单:系统默认目录与
# /home/<单个用户名>/.local/share/resifive;其余一律拒绝退出。
validate_state_dir() {
    case "$STATE_DIR" in
        /root/.local/share/resifive) return 0 ;;
        /home/*/.local/share/resifive)
            # case 的 * 会跨 / 匹配,须再精确核对只有一层用户名且无 .. 成分
            local _rest="${STATE_DIR#/home/}"
            local _user="${_rest%%/*}"
            if [ -n "$_user" ] && [ "$STATE_DIR" = "/home/${_user}/.local/share/resifive" ]; then
                return 0
            fi
            ;;
    esac
    return 1
}
if ! validate_state_dir; then
    echo "拒绝: STATE_DIR 不合法: ${STATE_DIR}" >&2
    echo "只允许 /root/.local/share/resifive 或 /home/<用户>/.local/share/resifive" >&2
    echo "请检查 RF_STATE_DIR 环境变量" >&2
    exit 1
fi
# G9:核实段的端口清单优先读 ports.json(端口同步后真机端口已变,
# 写死的 14443-14447 早过期了)。须在 --purge 删 STATE_DIR 之前读,
# 读不到再回落默认端口。
VERIFY_PORTS=(18081 14443 14444 14445 14446 14447 11801)
if [ -f "${STATE_DIR}/ports.json" ]; then
    if command -v python3 >/dev/null 2>&1; then
        _ports="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join(str(v) for v in d.values() if isinstance(v,int) and 1<=v<=65535))' "${STATE_DIR}/ports.json" 2>/dev/null || true)"
        if [ -n "$_ports" ]; then
            read -ra _port_arr <<< "$_ports"
            VERIFY_PORTS=(18081 "${_port_arr[@]}" 11801)
        fi
    fi
fi
# 面板域名只用来拼证书目录。公开仓库里不写真实域名:
# 证书新装在 /var/lib/resifive-acme/,旧装在 /var/lib/aimilivpn-acme/,
# 两处都认(v0.3.5)。没设 PANEL_DOMAIN 时自动找两处 *_ecc 目录;
# 找到多个时不猜、不取第一个(见下面 M27/G8),要求显式指定 PANEL_DOMAIN。
PANEL_DOMAIN="${PANEL_DOMAIN:-}"
# PANEL_DOMAIN 拼进证书目录路径前先校验:只允许域名/IPv4 字符,
# 含 / 或 .. 的值(如 ../../etc)会穿越到别的目录被 rm -rf。
if [ -n "$PANEL_DOMAIN" ]; then
    if ! printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$' \
        || [ "${#PANEL_DOMAIN}" -gt 253 ]; then
        echo "拒绝: PANEL_DOMAIN 不合法: ${PANEL_DOMAIN}" >&2
        exit 1
    fi
    case "$PANEL_DOMAIN" in
        *.*) ;;
        *) echo "拒绝: PANEL_DOMAIN 须是完整域名或 IPv4(含点): ${PANEL_DOMAIN}" >&2; exit 1 ;;
    esac
    case "$PANEL_DOMAIN" in
        .*|*.|-*|*-|*..*)
            echo "拒绝: PANEL_DOMAIN 形态不合法: ${PANEL_DOMAIN}" >&2
            exit 1 ;;
    esac
    # 纯数字点形态须是合法 IPv4(四段、每段 0-255)
    if printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[0-9.]+$'; then
        _ip_ok=1
        IFS=. read -ra _octs <<< "$PANEL_DOMAIN"
        [ "${#_octs[@]}" -eq 4 ] || _ip_ok=0
        for _oct in "${_octs[@]}"; do
            case "$_oct" in
                ''|*[!0-9]*) _ip_ok=0 ;;
                *) [ "$_oct" -le 255 ] || _ip_ok=0 ;;
            esac
        done
        if [ "$_ip_ok" != 1 ]; then
            echo "拒绝: PANEL_DOMAIN 不是合法 IPv4: ${PANEL_DOMAIN}" >&2
            exit 1
        fi
    fi
fi
CERT_AMBIGUOUS=0
ACME_CERT_AMBIGUOUS=0
CERT_DIRS=()
ACME_CERT_DIRS=()
if [ -n "$PANEL_DOMAIN" ]; then
    # 给了域名:新旧两处该域名的证书目录都算面板的(--remove-cert 一起删,
    # 默认保留时一起报保留)。
    CERT_DIR="/var/lib/resifive-acme/${PANEL_DOMAIN}_ecc"
    CERT_DIRS=("$CERT_DIR" "/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc")
    ACME_CERT_DIR="/root/.acme.sh/${PANEL_DOMAIN}_ecc"
else
    # M27/G8:原来用 ls *_ecc | head -n 1 取第一个,多域名时可能删错
    # 别人的证书(同目录下还有 AimiliVPN 的证书)。0 个=空,1 个=用它,
    # 多个=不猜,留空并记下清单,--remove-cert 时拒绝并要求显式指定
    # PANEL_DOMAIN。
    for d in /var/lib/resifive-acme/*_ecc /var/lib/aimilivpn-acme/*_ecc; do
        [ -d "$d" ] && CERT_DIRS+=("$d")
    done
    for d in /root/.acme.sh/*_ecc; do
        [ -d "$d" ] && ACME_CERT_DIRS+=("$d")
    done
    if [ "${#CERT_DIRS[@]}" -eq 1 ]; then
        CERT_DIR="${CERT_DIRS[0]}"
    elif [ "${#CERT_DIRS[@]}" -gt 1 ]; then
        CERT_DIR=""
        CERT_AMBIGUOUS=1
    else
        CERT_DIR=""
    fi
    if [ "${#ACME_CERT_DIRS[@]}" -eq 1 ]; then
        ACME_CERT_DIR="${ACME_CERT_DIRS[0]}"
    elif [ "${#ACME_CERT_DIRS[@]}" -gt 1 ]; then
        ACME_CERT_DIR=""
        ACME_CERT_AMBIGUOUS=1
    else
        ACME_CERT_DIR=""
    fi
fi

DRY_RUN=0; YES=0; PURGE=0; REMOVE_SB=0; REMOVE_CERT=0; REMOVE_ALL=0
for a in "$@"; do
    case "$a" in
        --dry-run) DRY_RUN=1 ;;
        --yes) YES=1 ;;
        --purge) PURGE=1 ;;
        --remove-singbox) REMOVE_SB=1 ;;
        --remove-cert) REMOVE_CERT=1 ;;
        --all) REMOVE_ALL=1; PURGE=1; REMOVE_SB=1; REMOVE_CERT=1 ;;
        *) echo "未知参数: $a"; exit 1 ;;
    esac
done

CLEARED=()
KEPT=()
FAILED=()

# run:干活的命令。dry-run 只打印,不执行。
run() {
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] $*"
        return 0
    fi
    "$@"
}

# M26:干跑时绝不能把"将删"报成"已删"。note_cleared 在 dry-run 下加
# [dry-run] 未执行前缀,最后清单标题也跟着改(见清单段)。
note_cleared() {
    if [ "$DRY_RUN" = 1 ]; then
        CLEARED+=("[dry-run] 未执行: $1")
        echo "  [dry-run] 未执行: $1"
    else
        CLEARED+=("$1")
        echo "  已清除: $1"
    fi
}
note_kept()    { KEPT+=("$1"); echo "  保留: $1"; }
note_failed()  { FAILED+=("$1"); echo "  !! 没清掉: $1"; }

# G3:把订阅软链指回五合一自己的 jhsub.txt。只动当前指向
# ${STATE_DIR}/subscription.txt 的软链,别的链接一律不动。
# --remove-singbox 时跳过(sb 自带卸载会处理 /etc/s-box 与 websbox)。
repoint_websbox_links() {
    [ "$REMOVE_SB" = 1 ] && return 0
    for link in /root/websbox/*/jhsub.txt; do
        [ -L "$link" ] || continue
        if [ "$(readlink "$link")" = "${STATE_DIR}/subscription.txt" ]; then
            run ln -sf /etc/s-box/jhsub.txt "$link" \
                && note_cleared "订阅软链已指回 /etc/s-box/jhsub.txt ($link)"
        fi
    done
}

# 第 9 步删证书的共用动作(--yes 与二次确认后都调它)。
remove_cert_dirs() {
    # 给了 PANEL_DOMAIN 时 CERT_DIRS 含新旧两处,一起删;没给时
    # CERT_DIRS 是扫描结果(单目录才走到这里,多目录已在上层拒绝)。
    local _dirs=()
    if [ -n "$PANEL_DOMAIN" ]; then
        _dirs=("${CERT_DIRS[@]}")
    elif [ -n "$CERT_DIR" ]; then
        _dirs=("$CERT_DIR")
    fi
    for _d in "${_dirs[@]}"; do
        if [ -d "$_d" ]; then
            run rm -rf "$_d" && note_cleared "证书目录 ${_d}"
        fi
    done
    if [ -n "$ACME_CERT_DIR" ] && [ -d "$ACME_CERT_DIR" ]; then
        run rm -rf "$ACME_CERT_DIR" \
            && note_cleared "acme.sh 证书 ${ACME_CERT_DIR}"
    fi
}

if [ "$(id -u)" -ne 0 ]; then
    echo "请用 root 跑这个脚本"; exit 1
fi

echo "ResiFive 卸载(对应 install.sh + 面板安装)"
echo "将清除:面板服务与文件、nginx 面板反代、/opt/resifive/、rf 命令、"
echo "        SoftEther 客户端、ResiFive 的 sing-box 配置与 OpenVPN 残留、"
echo "        ResiFive 的 cron。"
echo "绝不动:Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置。"
if [ "$REMOVE_ALL" = 1 ]; then
    echo "【一键卸载全部】将删净:面板服务/程序/数据/账号、五合一 sing-box"
    echo "  + sb 命令 + /etc/s-box + 订阅、nginx 面板站点(nginx 本身保留)、"
    echo "  证书与 acme、续期 cron、rf/resifive-panel 命令、隧道进程/接口/"
    echo "  策略路由/NAT、备份目录、SoftEther 客户端、ResiFive 日志。"
fi
if [ "$PURGE" = 1 ]; then
    echo "数据目录 ${STATE_DIR} 也会删除(--purge)。"
else
    echo "数据目录 ${STATE_DIR} 默认保留(节点积累库、配置),加 --purge 才删。"
fi
if [ "$REMOVE_SB" = 1 ]; then
    echo "sing-box 会用 sing-box-yg 自带卸载整个删掉(--remove-singbox)。"
else
    echo "sing-box 默认保留:有原配置备份就恢复,没备份就删掉 ResiFive 生成的配置并停服务(凭证不留)。"
fi
if [ "$REMOVE_CERT" = 1 ]; then
    echo "Let's Encrypt 证书也会删除(--remove-cert),没给 --yes 时删之前会再问一句。"
else
    echo "Let's Encrypt 证书默认保留。"
fi
if [ "$DRY_RUN" = 1 ]; then
    echo "模式: dry-run(只打印,不执行任何删除)"
elif [ "$YES" = 0 ]; then
    printf "确认卸载? [y/N] "
    read -r ans
    case "$ans" in
        y|Y|yes|YES) ;;
        *) echo "已取消"; exit 0 ;;
    esac
fi

# ------------------------------------------------------------------
# 1. 先断隧道(不断就删不干净 tun0),再停面板服务
# ------------------------------------------------------------------
echo "[1/9] 断开隧道、停面板服务…"
if [ -x "$RF_BIN" ]; then
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] $RF_BIN disconnect (如果连着隧道)"
    else
        "$RF_BIN" disconnect >/dev/null 2>&1 || true
    fi
fi
# 注意:不要用 `systemctl list-unit-files | grep -q` 来判断服务在不在。
# 脚本开了 pipefail,grep -q 一匹配就退出、systemctl 写管道时收到
# SIGPIPE(141),整条管道就报失败,服务明明在也判成不存在。
# 直接看单元文件在不在(再加 is-active 兜底),不走管道。
if [ -f "/etc/systemd/system/${PANEL_SERVICE}.service" ] \
    || systemctl is-active --quiet "$PANEL_SERVICE" 2>/dev/null; then
    run systemctl stop "$PANEL_SERVICE" || note_failed "停面板服务"
    run systemctl disable "$PANEL_SERVICE" || note_failed "禁面板服务自启"
    if [ "$DRY_RUN" = 0 ] && ! systemctl is-active --quiet "$PANEL_SERVICE" 2>/dev/null; then
        note_cleared "面板服务已停(resifive-panel)"
    elif [ "$DRY_RUN" = 1 ]; then
        note_cleared "面板服务已停(resifive-panel)"
    else
        note_failed "面板服务还在跑"
    fi
else
    echo "  面板服务本来就不存在,跳过"
fi

# ------------------------------------------------------------------
# 2. 删面板文件与 systemd 单元
# ------------------------------------------------------------------
echo "[2/9] 删面板文件…"
if [ -d "$PANEL_DIR" ]; then
    run rm -rf "$PANEL_DIR" && note_cleared "面板文件 ${PANEL_DIR}"
else
    echo "  面板目录本来就不存在,跳过"
fi
if [ -f "/etc/systemd/system/${PANEL_SERVICE}.service" ]; then
    run rm -f "/etc/systemd/system/${PANEL_SERVICE}.service" \
        && note_cleared "面板 systemd 单元"
    run systemctl daemon-reload || true
else
    echo "  面板 systemd 单元本来就不存在,跳过"
fi

# ------------------------------------------------------------------
# 3. 删 nginx 面板反代,恢复 nginx 到装面板之前的状态
# ------------------------------------------------------------------
echo "[3/9] 删 nginx 面板反代配置…"
if [ -f "$NGINX_CONF" ]; then
    run rm -f "$NGINX_CONF" && note_cleared "nginx 面板反代 ${NGINX_CONF}"
    if [ "$DRY_RUN" = 0 ]; then
        # B3:本机没装 nginx 时 nginx -t 返回 127,旧写法会记一笔失败;
        # 其实反代文件已删干净,直接跳过检查。
        if ! command -v nginx >/dev/null 2>&1; then
            echo "  本机没装 nginx,跳过 nginx -t(反代文件已删)"
        elif nginx -t >/dev/null 2>&1; then
            run systemctl reload nginx && echo "  nginx 配置检查通过,已重载"
        else
            note_failed "nginx -t 没过,没重载(请手工检查)"
        fi
    else
        echo "[dry-run] nginx -t && systemctl reload nginx"
    fi
else
    echo "  nginx 面板反代本来就不存在,跳过"
fi

# ------------------------------------------------------------------
# 4. 删 ResiFive 命令行工具
# ------------------------------------------------------------------
echo "[4/9] 删 ResiFive 命令行工具…"
if [ -L "$RF_BIN" ] || [ -f "$RF_BIN" ]; then
    run rm -f "$RF_BIN" && note_cleared "命令 ${RF_BIN}"
else
    echo "  rf 命令本来就不存在,跳过"
fi
# 二进制模式的面板命令链(源码模式没有这个链接)
if [ -L "$PANEL_BIN" ] || [ -f "$PANEL_BIN" ]; then
    run rm -f "$PANEL_BIN" && note_cleared "面板命令 ${PANEL_BIN}"
fi
# /opt/resifive 整目录删除覆盖二进制本体(lib/rf、lib/panel、
# .install-mode、VERSION、panel/static),不单独逐个删
if [ -d "$RESIFIVE_DIR" ]; then
    run rm -rf "$RESIFIVE_DIR" && note_cleared "程序目录 ${RESIFIVE_DIR}"
else
    echo "  ${RESIFIVE_DIR} 本来就不存在,跳过"
fi
# B-F5⑦/H14②:install.sh 每次覆盖前留的旧版备份 /opt/resifive.bak-*
# 在 /opt/resifive 之外,上面 rm -rf /opt/resifive 删不到,须单独清。
for _bak in /opt/resifive.bak-* /opt/resifive.new-* /opt/resifive.failed-*; do
    [ -e "$_bak" ] || continue
    run rm -rf "$_bak" && note_cleared "旧版程序备份/升级临时目录 $_bak"
done

# ------------------------------------------------------------------
# 5. sing-box:恢复原配置,或整个卸掉(按选项)
# ------------------------------------------------------------------
echo "[5/9] 处理 sing-box…"
if [ "$REMOVE_SB" = 1 ]; then
    echo "  用 sing-box-yg 自带卸载(菜单 2)删掉整个 sing-box…"
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] 未执行: 下载 sing-box-yg 安装器(固定 commit,校验 SHA-256)后喂菜单 2 卸载"
        note_cleared "sing-box(整个删掉)"
    else
        # B8/H9:原来每次从 GitHub main 拉最新安装器再喂菜单 2。现固定到
        # 已核实的 commit(菜单 2=删除卸载,见该版 sb.sh 第 4319 行),下载
        # 后先验 SHA-256 再执行,失败即停。
        _sb_tmp="$(mktemp)"
        if curl -fsSL --retry 3 --max-time 120 -o "$_sb_tmp" "$SB_YG_INSTALLER" \
            && echo "${SB_YG_SHA256}  ${_sb_tmp}" | sha256sum -c - >/dev/null 2>&1 \
            && printf '2\n' | bash "$_sb_tmp" >/dev/null 2>&1; then
            note_cleared "sing-box(整个删掉,sing-box-yg 自带卸载)"
        else
            note_failed "sing-box 卸载(安装器下载/校验失败,或看一眼 sb 菜单手工卸)"
        fi
        rm -f "$_sb_tmp"
    fi
    # v0.3.11:--all/--remove-singbox 删后扫尾,不信 sb 自带卸载删干净:
    # 服务停用+单元、/etc/s-box、sb 命令、websbox 订阅目录全清。
    run systemctl stop sing-box 2>/dev/null || true
    run systemctl disable sing-box 2>/dev/null || true
    for _f in /etc/systemd/system/sing-box.service \
              /lib/systemd/system/sing-box.service \
              /usr/local/bin/sb /usr/bin/sb; do
        if [ -e "$_f" ]; then
            run rm -f "$_f" && note_cleared "sing-box 残留 $_f"
        fi
    done
    if [ -d /etc/s-box ]; then
        run rm -rf /etc/s-box && note_cleared "五合一配置目录 /etc/s-box"
    fi
    if [ -d /root/websbox ]; then
        run rm -rf /root/websbox && note_cleared "五合一订阅目录 /root/websbox"
    fi
    run systemctl daemon-reload 2>/dev/null || true
else
    if [ -f "$SB_BACKUP" ]; then
        if [ "$DRY_RUN" = 1 ]; then
            echo "[dry-run] 未执行: cp ${SB_BACKUP} ${SB_TARGET} && systemctl restart sing-box"
            note_cleared "sing-box 配置已恢复原版(备份 ${SB_BACKUP})"
        else
            if cp "$SB_BACKUP" "$SB_TARGET" && systemctl restart sing-box 2>/dev/null; then
                note_cleared "sing-box 配置已恢复原版(备份 ${SB_BACKUP}),服务已重启"
            else
                note_failed "sing-box 配置恢复(备份在,再手动 cp 一次)"
            fi
        fi
        # G2:恢复原配置后,ResiFive 生成的分协议订阅文件不再有效,删掉。
        # jhsub.txt 不删:五合一脚本自己的生成器也写它,删了订阅 URL 会
        # 404,留给 sb 菜单重建时覆盖。
        for f in vl_reality.txt vm_ws_tls.txt hy2.txt tuic5.txt an.txt; do
            if [ -f "/etc/s-box/$f" ]; then
                run rm -f "/etc/s-box/$f" \
                    && note_cleared "ResiFive 生成的分协议订阅文件 /etc/s-box/$f"
            fi
        done
        repoint_websbox_links
    elif [ -f "$SB_TARGET" ]; then
        # S3(卸载侧):以前这里是"无备份就保留",但这份 sb.json 是
        # ResiFive 生成的,出站指着随卸载被杀的隧道代理(127.0.0.1:11801),
        # 留下等于 5 个节点全断、凭证继续监听。改为明确删除并停服务。
        # G1 第三点:同时告诉用户从未生成过原配置备份,想恢复请跑
        # sb 菜单 1 重装五合一。
        echo "  没找到 sing-box-yg 原配置备份,${SB_TARGET} 是 ResiFive 生成的:"
        echo "  出站指着卸载后就不存在的隧道代理,留下会让 5 个节点全断,"
        echo "  且全部 5 协议凭证会继续监听,所以现在明确删除它并停 sing-box。"
        echo "  注意:从未生成过原配置备份,想恢复请跑 sb 菜单 1 重装五合一"
        if [ "$DRY_RUN" = 1 ]; then
            echo "[dry-run] 未执行: systemctl stop sing-box && rm -f ${SB_TARGET}"
            note_cleared "ResiFive 生成的 sing-box 配置 ${SB_TARGET}(无原备份,删除并停服务)"
        elif [ "$YES" = 0 ]; then
            printf "  确认删除 %s 并停 sing-box? [y/N] " "$SB_TARGET"
            read -r ans
            case "$ans" in
                y|Y|yes|YES)
                    run systemctl stop sing-box 2>/dev/null || true
                    run rm -f "$SB_TARGET" \
                        && note_cleared "ResiFive 生成的 sing-box 配置 ${SB_TARGET}(无原备份,已删除,服务已停)"
                    ;;
                *) note_kept "sing-box 配置 ${SB_TARGET}(你取消了删除,凭证仍在监听!)" ;;
            esac
        else
            run systemctl stop sing-box 2>/dev/null || true
            run rm -f "$SB_TARGET" \
                && note_cleared "ResiFive 生成的 sing-box 配置 ${SB_TARGET}(无原备份,已删除,服务已停)"
        fi
        # 无备份分支同样删分协议订阅文件、指回软链(配置都没了,链接失效)
        for f in vl_reality.txt vm_ws_tls.txt hy2.txt tuic5.txt an.txt; do
            if [ -f "/etc/s-box/$f" ]; then
                run rm -f "/etc/s-box/$f" \
                    && note_cleared "ResiFive 生成的分协议订阅文件 /etc/s-box/$f"
            fi
        done
        repoint_websbox_links
    else
        echo "  sing-box 配置本来就不存在,跳过"
    fi
    # M6/S3 附带:rf singbox --apply 每次覆盖前留的 sb.json.bak-<时间>
    # 是 ResiFive 自己的时间戳备份,配置恢复/删除后一并清掉,别留旧
    # 凭证在里面。注意 sb.json.yg-backup 不删:它是五合一原配置的
    # 唯一备份,留给以后重装恢复用。
    for _bak in /etc/s-box/sb.json.bak-*; do
        [ -e "$_bak" ] || continue
        run rm -f "$_bak" \
            && note_cleared "ResiFive 的 sing-box 配置备份 $_bak"
    done
    note_kept "sing-box 本体(默认保留,只处理了配置)"
fi

# ------------------------------------------------------------------
# 6. SoftEther 客户端:停服务、删单元、删文件
# ------------------------------------------------------------------
echo "[6/9] 删 SoftEther 客户端…"
# G7:Ubuntu apt 路线装的 softether-vpnclient/softether-vpncmd 不写
# /usr/libexec/softether、也不写 /etc/systemd/system 单元,旧脚本只删
# 这两处,apt 包原样留下。包名与单元名须先探测到才动——rn-sjc 是
# Debian 源码路线,不受影响;单元名用 systemctl 现场探测,不写死没
# 核实过的名字(若 apt 包自带单元在 /lib/systemd/system 下,探测会找到)。
# 注意:dpkg -l | grep 不带 -q(见第 1 步注释),grep 读完输出才不会
# 让 dpkg 收 SIGPIPE。
if dpkg -l 2>/dev/null | grep "^ii  *softether-vpnclient" >/dev/null; then
    echo "  探测到 apt 安装的 softether-vpnclient,走 apt 卸载…"
    SE_UNIT="$(systemctl list-unit-files 2>/dev/null | awk '$1 ~ /^softether.*\.service$/ {print $1; exit}')"
    if [ -n "${SE_UNIT:-}" ]; then
        run systemctl stop "$SE_UNIT" 2>/dev/null || note_failed "停 SoftEther 服务($SE_UNIT)"
        run systemctl disable "$SE_UNIT" 2>/dev/null || note_failed "禁 SoftEther 自启($SE_UNIT)"
    else
        echo "  没探测到 softether 的 systemd 单元,跳过停/禁"
    fi
    if dpkg -l 2>/dev/null | grep "^ii  *softether-vpncmd" >/dev/null; then
        run apt-get purge -y softether-vpnclient softether-vpncmd \
            && note_cleared "SoftEther apt 包(softether-vpnclient/softether-vpncmd)"
    else
        run apt-get purge -y softether-vpnclient \
            && note_cleared "SoftEther apt 包(softether-vpnclient)"
    fi
    run systemctl daemon-reload || true
else
    echo "  没探测到 apt 安装的 softether-vpnclient,跳过 apt 卸载"
fi
# B4:只在单元文件确实存在时才删、才报"已清除";rm -f 对不存在的
# 文件也返回 0,旧写法会谎报。
if [ -f /etc/systemd/system/softether-vpnclient.service ] \
    || systemctl is-active --quiet softether-vpnclient 2>/dev/null; then
    run systemctl stop softether-vpnclient 2>/dev/null || note_failed "停 SoftEther 服务"
    run systemctl disable softether-vpnclient 2>/dev/null || note_failed "禁 SoftEther 自启"
    if [ -f /etc/systemd/system/softether-vpnclient.service ]; then
        run rm -f /etc/systemd/system/softether-vpnclient.service \
            && note_cleared "SoftEther systemd 单元"
    else
        echo "  SoftEther 单元文件不在 /etc/systemd/system,可能在别处,已只停/禁服务"
    fi
    run systemctl daemon-reload || true
else
    echo "  SoftEther 服务本来就不存在,跳过"
fi
if [ -d "/usr/libexec/softether" ]; then
    run rm -rf /usr/libexec/softether && note_cleared "SoftEther 文件 /usr/libexec/softether"
else
    echo "  SoftEther 文件本来就不存在,跳过"
fi

# ------------------------------------------------------------------
# 7. OpenVPN:清 ResiFive 的配置与隧道残留(软件包本身保留)
# ------------------------------------------------------------------
echo "[7/9] 清 OpenVPN 残留…"
# H15:tun0 不一定是我们的(AimiliVPN 等工具也用 tun 接口),删之前先
# 确认归属:只有 ResiFive 自己的 openvpn 在跑,或 table 101 里有指着
# tun0 的自有路由,才认定是本工具建的;否则只清自有路由,不删接口。
TUN0_OURS=0
# L15:不用 pgrep/pkill -f 子串匹配(命令行里含该子串的无关进程会被
# 误判/误杀,例如正编辑 uninstall.sh 的编辑器、或含该字符串的 shell
# 命令行)。改用 python 逐个读 /proc/<pid>/cmdline,只认 argv 元素
# 精确命中的:openvpn 须是 argv 元素且 --config 后紧跟自有配置文件
# STATE_DIR/node.ovpn;隧道代理须同时有自有程序元素(源码模式
# rf.py 结尾,或二进制模式 /opt/resifive/lib/ 下的 rf/
# resifive-panel)与精确元素 "_proxy"。
_has_resifive_openvpn() {
    python3 - "$STATE_DIR/node.ovpn" <<'PYEOF' 2>/dev/null
import os, sys
target = sys.argv[1]
for pid in os.listdir("/proc"):
    if not pid.isdigit():
        continue
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            argv = [a.decode("utf-8", "replace")
                    for a in f.read().split(b"\0") if a]
    except OSError:
        continue
    if not any(a == "openvpn" or a.endswith("/openvpn") for a in argv):
        continue
    if "--config" in argv:
        i = argv.index("--config")
        if i + 1 < len(argv) and argv[i + 1] == target:
            sys.exit(0)
sys.exit(1)
PYEOF
}

_kill_resifive_openvpn() {
    python3 - "$STATE_DIR/node.ovpn" <<'PYEOF' 2>/dev/null || true
import os, signal, sys
target = sys.argv[1]
for pid in os.listdir("/proc"):
    if not pid.isdigit():
        continue
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            argv = [a.decode("utf-8", "replace")
                    for a in f.read().split(b"\0") if a]
    except OSError:
        continue
    if not any(a == "openvpn" or a.endswith("/openvpn") for a in argv):
        continue
    if "--config" in argv:
        i = argv.index("--config")
        if i + 1 < len(argv) and argv[i + 1] == target:
            try:
                os.kill(int(pid), signal.SIGTERM)
                print(f"  已停 ResiFive openvpn (PID {pid})")
            except OSError:
                pass
PYEOF
}

_kill_tunnel_proxy() {
    python3 - <<'PYEOF' 2>/dev/null || true
import os, signal
for pid in os.listdir("/proc"):
    if not pid.isdigit():
        continue
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            argv = [a.decode("utf-8", "replace")
                    for a in f.read().split(b"\0") if a]
    except OSError:
        continue
    own = any(a.endswith("rf.py") or a in (
        "/opt/resifive/lib/rf/rf",
        "/opt/resifive/lib/panel/resifive-panel",
        "/usr/local/bin/rf", "/usr/local/bin/resifive-panel")
        for a in argv)
    if own and "_proxy" in argv:
        try:
            os.kill(int(pid), signal.SIGTERM)
            print(f"  已停隧道 SOCKS5 代理 (PID {pid})")
        except OSError:
            pass
PYEOF
}

if _has_resifive_openvpn; then
    TUN0_OURS=1
fi
if ip route show table 101 2>/dev/null | grep "dev tun0" >/dev/null; then
    TUN0_OURS=1
fi
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 未执行: 杀残留 openvpn 进程与 nobody 隧道代理,清自有策略路由"
    echo "[dry-run] 未执行: tun0 是本工具建的才删(否则只清自有路由)"
    note_cleared "OpenVPN/策略路由残留(按归属清理)"
else
    # L15:见上,不用 pkill -f 子串匹配,改用精确 argv 匹配的 helper。
    _kill_resifive_openvpn
    # G6:nobody 身份的隧道 SOCKS5 代理(rf.py _proxy)是 start_new_session
    # 的孤儿进程,state.json 一丢 rf disconnect 就杀不到它;这里按精确
    # argv 匹配补杀,避免误杀别的 python 进程。
    _kill_tunnel_proxy
    sleep 1
    if [ "$TUN0_OURS" = 1 ] && ip link show tun0 >/dev/null 2>&1; then
        ip link delete tun0 2>/dev/null \
            && note_cleared "残留隧道接口 tun0(已确认是 ResiFive 建的)" \
            || note_failed "删 tun0"
    elif ip link show tun0 >/dev/null 2>&1; then
        echo "  tun0 存在但不是 ResiFive 建的(没查到自有 openvpn/路由),不删接口,只清自有路由"
        note_kept "隧道接口 tun0(非 ResiFive 创建,未动)"
    else
        echo "  tun0 本来就不存在,跳过"
    fi
    # G5(已按 H16 改表号):ResiFive 现用独立表 101,不再 flush 整张表。
    # 只删自有三样:fwmark 0x1/priority 100 的 rule、mangle MARK 规则、
    # table 101 里的 default 路由。历史遗留的 table 100 只删
    # default dev tun0 这一条路由,绝不 flush table 100(AimiliVPN 也在用)。
    ip rule del fwmark 0x1 lookup 101 priority 100 2>/dev/null || true
    iptables -t mangle -D OUTPUT -m owner --uid-owner nobody -j MARK --set-mark 0x1 2>/dev/null || true
    ip route del default dev tun0 table 101 2>/dev/null || true
    ip route del default dev tun0 table 100 2>/dev/null || true
    # v0.3.11:自有隧道 tun-rf101 的 NAT MASQUERADE + 接口一并清
    # (旧版卸载漏了,卸载后 NAT 规则还挂着)。
    while iptables -t nat -D POSTROUTING -o tun-rf101 -j MASQUERADE \
            2>/dev/null; do :; done
    ip rule del fwmark 0x1 lookup 101 priority 100 2>/dev/null || true
    if ip link show tun-rf101 >/dev/null 2>&1; then
        ip link delete tun-rf101 2>/dev/null \
            && note_cleared "自有隧道接口 tun-rf101 + NAT 规则" \
            || note_failed "删 tun-rf101"
    fi
    echo "  策略路由残留已清(只删 ResiFive 自有规则,未 flush 任何整表)"
fi
echo "  openvpn 软件包本身保留(通用工具,别的程序可能用它)"
note_kept "openvpn 软件包(只清了 ResiFive 的配置与隧道)"

# ------------------------------------------------------------------
# 8. ResiFive 的 cron 与数据目录
# ------------------------------------------------------------------
echo "[8/9] 清 ResiFive 的 cron 与数据…"
# cron:只删含 resifive 的行/文件,别的 cron 一行不动。
found_cron=0
for f in /etc/cron.d/*; do
    [ -f "$f" ] || continue
    if grep -i "resifive" "$f" >/dev/null 2>&1; then
        found_cron=1
        case "$f" in
            # B2/H15:文件名本身含 resifive 的是本工具专属文件,整删;
            # 共享文件(别的任务也在里面)只删含 resifive 的行,别的一行不动。
            *resifive*) run rm -f "$f" && note_cleared "cron 文件 $f" ;;
            *) # B-F5②:共享文件只删含 resifive 的行;删完若只剩空行
               # (或本来就是空文件),整文件删掉,别留一个无用空文件
               # 在 /etc/cron.d 里。先算删完还剩什么,再决定删行还是删文件。
               if grep -vi "resifive" "$f" | grep -q '[^[:space:]]'; then
                   run sed -i '/resifive/Id' "$f" && note_cleared "cron 文件 $f 里的 ResiFive 行"
               else
                   run rm -f "$f" && note_cleared "cron 文件 $f(删完 ResiFive 行后已空,整文件删除)"
               fi ;;
        esac
    fi
done
# 同上:crontab -l | grep -qi 也有 SIGPIPE 问题。先把 crontab 存下来,
# 再用 bash 自身做不区分大小写的子串匹配,不走管道、不调 grep。
CRONTAB_TXT="$(crontab -l 2>/dev/null || true)"
if [[ "${CRONTAB_TXT,,}" == *resifive* ]]; then
    found_cron=1
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] 未执行: 从 root crontab 删含 resifive 的行"
        note_cleared "root crontab 里的 ResiFive 行"
    else
        # B1:原来 grep -v 零行输出时返回 1,pipefail 下整条管道报失败,
        # 其实 crontab 已成功清空。改走临时文件隔断 pipefail。
        TMP_CRONTAB="$(mktemp)"
        crontab -l 2>/dev/null | grep -vi "resifive" > "$TMP_CRONTAB" || true
        if crontab "$TMP_CRONTAB" 2>/dev/null; then
            note_cleared "root crontab 里的 ResiFive 行"
        else
            note_failed "清 root crontab 里的 ResiFive 行"
        fi
        rm -f "$TMP_CRONTAB"
    fi
fi
[ "$found_cron" = 0 ] && echo "  没找到 ResiFive 的 cron,跳过"
# G4:证书续期脚本本体。cron 删了它就不会再跑,但文件留下以后任何
# cron 再指到它就会去续一个已不存在的面板域名,所以本体也要删。
# (续期脚本由 panel/install-panel.sh 部署,路径两边保持一致。)
# B-F5⑦/H14①:续期日志 /var/log/resifive-cert-renew.log 也一并清掉,
# 不留旧日志;它只是 cron 重定向的日志,删了不影响别的程序。
if [ -f /usr/local/bin/resifive-cert-renew.sh ]; then
    run rm -f /usr/local/bin/resifive-cert-renew.sh \
        && note_cleared "证书续期脚本 /usr/local/bin/resifive-cert-renew.sh"
fi
if [ -f /var/log/resifive-cert-renew.log ]; then
    run rm -f /var/log/resifive-cert-renew.log \
        && note_cleared "证书续期日志 /var/log/resifive-cert-renew.log"
fi
# 面板一键卸载把脚本拷到 /tmp 跑、日志也写 /tmp,删净不留残留
# (删正在跑的脚本副本安全:bash 已打开该文件,清单照常打印)。
for _f in /tmp/resifive-uninstall.sh /tmp/resifive-uninstall.log; do
    if [ -e "$_f" ]; then
        run rm -f "$_f" && note_cleared "一键卸载临时文件 $_f"
    fi
done
# H17:订阅 token 是凭证级秘密,卸载时显式删掉(不依赖 --purge;
# 面板已卸,留着它只剩泄露风险,重装会生成新的,客户端地址须更新)。
if [ -f "${STATE_DIR}/sub-token.json" ]; then
    run rm -f "${STATE_DIR}/sub-token.json" "${STATE_DIR}/sub-token.json.lock" \
        && note_cleared "订阅 token ${STATE_DIR}/sub-token.json(旧订阅地址随之失效)"
fi
# 恢复前自动备份含全部凭证(明文),同订阅 token 一样卸载即删,
# 不依赖 --purge;用户自己导出的备份文件不在这里,不受影响。
if [ -d "${STATE_DIR}/backups" ]; then
    run rm -rf "${STATE_DIR}/backups" \
        && note_cleared "恢复前自动备份 ${STATE_DIR}/backups(含凭证)"
fi
# 资源共享邀请含长期 token,同订阅 token 一样卸载即删,不依赖 --purge。
if [ -f "${STATE_DIR}/share-invites.json" ] || [ -f "${STATE_DIR}/share-token.json" ]; then
    run rm -f "${STATE_DIR}/share-invites.json" "${STATE_DIR}/share-token.json" \
        && note_cleared "资源共享邀请 ${STATE_DIR}/share-invites.json(旧邀请随之失效)"
fi
if [ "$PURGE" = 1 ]; then
    if [ -d "$STATE_DIR" ]; then
        run rm -rf "$STATE_DIR" && note_cleared "数据目录 ${STATE_DIR}(--purge)"
    else
        echo "  数据目录本来就不存在,跳过"
    fi
else
    if [ -d "$STATE_DIR" ]; then
        echo "  数据目录 ${STATE_DIR} 保留(节点积累库、配置、凭证都在里面)"
        note_kept "数据目录 ${STATE_DIR}(积累的节点都在,加 --purge 才删)"
    else
        echo "  数据目录本来就不存在,跳过"
    fi
fi

# ------------------------------------------------------------------
# 9. 证书:默认保留,删之前再问一句
# ------------------------------------------------------------------
echo "[9/9] 证书…"
if [ "$REMOVE_CERT" = 1 ]; then
    # --remove-cert 前警告:sing-box 默认保留,其 TLS 入站仍引用已删
    # 证书,下次重启 sing-box 就起不来;要么先改配置、要么连 sing-box
    # 一起卸(--remove-singbox)。
    echo "  警告:若 sing-box 保留,其 TLS 入站仍引用这些证书,"
    echo "  删完证书下次重启 sing-box 会起不来。请先确认 sing-box"
    echo "  已改走别的证书,或加 --remove-singbox 一起卸掉。"
    if [ "$CERT_AMBIGUOUS" = 1 ] || [ "$ACME_CERT_AMBIGUOUS" = 1 ]; then
        # M27/G8:多个证书目录且没给 PANEL_DOMAIN,不猜、不删第一个。
        echo "  找到多个证书目录,无法确定哪一个是面板的,请设 PANEL_DOMAIN 再删:"
        printf '  %s\n' "${CERT_DIRS[@]}" "${ACME_CERT_DIRS[@]}"
        note_failed "证书目录不明确,未删(请设 PANEL_DOMAIN 再跑 --remove-cert)"
    elif [ "$DRY_RUN" = 1 ]; then
        # B6:干跑不 read、不删,只打印将删的目录。
        _cert_planned=0
        if [ -n "$PANEL_DOMAIN" ]; then
            for _d in "${CERT_DIRS[@]}"; do
                if [ -d "$_d" ]; then
                    echo "[dry-run] 未执行: rm -rf ${_d}"
                    _cert_planned=1
                fi
            done
        elif [ -n "$CERT_DIR" ] && [ -d "$CERT_DIR" ]; then
            echo "[dry-run] 未执行: rm -rf ${CERT_DIR}"
            _cert_planned=1
        fi
        if [ -n "$ACME_CERT_DIR" ] && [ -d "$ACME_CERT_DIR" ]; then
            echo "[dry-run] 未执行: rm -rf ${ACME_CERT_DIR}"
            _cert_planned=1
        fi
        if [ "$_cert_planned" = 1 ]; then
            note_cleared "Let's Encrypt 证书(见上)"
        else
            echo "  证书目录本来就不存在,跳过"
        fi
    elif [ "$YES" = 0 ]; then
        # B5:--yes 的承诺是不交互确认,只有没给 --yes 时才二次确认。
        printf "真的要删 Let's Encrypt 证书吗?面板域名以后就不能用 HTTPS 了。 [y/N] "
        read -r ans
        case "$ans" in
            y|Y|yes|YES) remove_cert_dirs ;;
            *) note_kept "Let's Encrypt 证书(你取消了删除)" ;;
        esac
    else
        remove_cert_dirs
    fi
else
    if [ "$CERT_AMBIGUOUS" = 1 ]; then
        echo "  找到多个证书目录,未设 PANEL_DOMAIN,无法确定面板证书,全部保留:"
        printf '  %s\n' "${CERT_DIRS[@]}"
        note_kept "Let's Encrypt 证书(多目录未指定,全部保留)"
    elif [ -n "$PANEL_DOMAIN" ]; then
        _kept_any=0
        for _d in "${CERT_DIRS[@]}"; do
            if [ -d "$_d" ]; then
                note_kept "Let's Encrypt 证书 ${_d}(默认保留)"
                _kept_any=1
            fi
        done
        [ "$_kept_any" = 0 ] && echo "  证书目录本来就不存在,跳过"
    elif [ -n "$CERT_DIR" ] && [ -d "$CERT_DIR" ]; then
        note_kept "Let's Encrypt 证书 ${CERT_DIR}(默认保留)"
    else
        echo "  证书目录本来就不存在,跳过"
    fi
fi

if [ "$REMOVE_ALL" = 1 ]; then
    # acme.sh 本体(本项目装的 ~/.acme.sh)+ 证书根目录 + 日志/锁
    for _d in /root/.acme.sh /var/lib/resifive-acme; do
        if [ -d "$_d" ]; then
            run rm -rf "$_d" && note_cleared "acme 残留 $_d"
        fi
    done
    for _f in /var/log/resifive-cert-renew.log \
              /run/resifive-updater.lock; do
        if [ -e "$_f" ]; then
            run rm -f "$_f" && note_cleared "ResiFive 日志/锁 $_f"
        fi
    done
    for _f in /var/log/resifive*.log; do
        [ -e "$_f" ] || continue
        run rm -f "$_f" && note_cleared "ResiFive 日志 $_f"
    done
fi

# ------------------------------------------------------------------
# 核实:服务不在、文件不在、端口释放
# ------------------------------------------------------------------
echo
echo "核实(服务、文件、端口)…"
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 未执行核实;核实会检查:面板服务不在、文件不在、端口释放(清单见 ports.json 或默认 14443-14447)、cron/策略路由/订阅文件无残留、/tmp 一键卸载临时文件已清、sing-box 本体二进制残留提示"
else
    for svc in resifive-panel softether-vpnclient; do
        : # sing-box 单独在下面按 REMOVE_SB 验
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            note_failed "服务 $svc 还在跑"
        fi
    done
    for f in "$PANEL_DIR" "$RESIFIVE_DIR" "$RF_BIN" "$PANEL_BIN" \
             "$NGINX_CONF" \
             /usr/libexec/softether /etc/systemd/system/resifive-panel.service \
             /etc/systemd/system/softether-vpnclient.service; do
        if [ -e "$f" ]; then
            note_failed "文件还在: $f"
        fi
    done
    # G9:补验 --purge、cron、策略路由与 G2-G4 的残留。
    if [ "$PURGE" = 1 ] && [ -e "$STATE_DIR" ]; then
        note_failed "数据目录还在: $STATE_DIR"
    fi
    if crontab -l 2>/dev/null | grep -i resifive >/dev/null; then
        note_failed "root crontab 里还有 resifive 行"
    fi
    for f in /etc/cron.d/*; do
        [ -f "$f" ] || continue
        if grep -i resifive "$f" >/dev/null 2>&1; then
            note_failed "cron 文件还有 resifive: $f"
        fi
    done
    if ip rule show 2>/dev/null | grep "fwmark 0x1 lookup 101" >/dev/null; then
        note_failed "策略路由规则还在(fwmark 0x1/table 101)"
    fi
    if ip rule show 2>/dev/null | grep "fwmark 0x1 lookup 100" >/dev/null; then
        note_failed "策略路由规则还在(fwmark 0x1/table 100 历史遗留)"
    fi
    [ -f /usr/local/bin/resifive-cert-renew.sh ] \
        && note_failed "证书续期脚本还在"
    # B-F5⑦/H14:续期日志与旧版程序备份也应清掉,留一个算一个失败
    [ -f /var/log/resifive-cert-renew.log ] \
        && note_failed "证书续期日志还在: /var/log/resifive-cert-renew.log"
    for _bak in /opt/resifive.bak-* /opt/resifive.new-* /opt/resifive.failed-*; do
        [ -e "$_bak" ] && note_failed "旧版程序备份/升级临时目录还在: $_bak"
    done
    for _f in /tmp/resifive-uninstall.sh /tmp/resifive-uninstall.log; do
        [ -e "$_f" ] && note_failed "一键卸载临时文件还在: $_f"
    done
    for f in /etc/s-box/vl_reality.txt /etc/s-box/vm_ws_tls.txt \
             /etc/s-box/hy2.txt /etc/s-box/tuic5.txt /etc/s-box/an.txt; do
        [ -f "$f" ] && note_failed "分协议订阅文件还在: $f"
    done
    for p in "${VERIFY_PORTS[@]}"; do
        # 不用 grep -q(见第 1 步注释):不带 -q,grep 会读完 ss 的全部输出。
        if ss -ltn 2>/dev/null | grep ":${p} " >/dev/null; then
            # G6:11801 是 ResiFive 自己的隧道代理端口,还在监听就是没清
            # 干净,记失败;其余端口可能是保留的 sing-box 在跑,只提示。
            if [ "$p" = 11801 ]; then
                note_failed "端口 11801 还在监听(隧道代理没杀掉)"
            else
                echo "  注意:端口 ${p} 还在监听(可能是 sing-box 还在跑,见第 5 步)"
            fi
        fi
    done
    if [ "$REMOVE_SB" = 1 ]; then
        systemctl is-active --quiet sing-box 2>/dev/null \
            && note_failed "sing-box 服务还在跑"
        for f in /etc/s-box /root/websbox /usr/local/bin/sb \
                 /etc/systemd/system/sing-box.service; do
            [ -e "$f" ] && note_failed "五合一残留还在: $f"
        done
        # sing-box 本体二进制:sb 自带卸载删 /etc/s-box 里的,
        # /usr/local/bin、/usr/bin 下的可能是用户自装的,不擅自删,
        # 明确提示残留位置,手工确认后再删。
        for f in /etc/s-box/sing-box /usr/local/bin/sing-box \
                 /usr/bin/sing-box; do
            if [ -e "$f" ]; then
                note_failed "sing-box 本体二进制还在: $f(确认不用了手工删: rm -f $f)"
            fi
        done
    fi
    if [ "$REMOVE_ALL" = 1 ]; then
        for f in /root/.acme.sh /var/lib/resifive-acme "$STATE_DIR"; do
            [ -e "$f" ] && note_failed "全清残留还在: $f"
        done
        ip link show tun-rf101 >/dev/null 2>&1 \
            && note_failed "tun-rf101 接口还在"
        iptables -t nat -C POSTROUTING -o tun-rf101 -j MASQUERADE \
            2>/dev/null && note_failed "NAT MASQUERADE 规则还在"
    fi
    echo "  核实完毕"
fi

# ------------------------------------------------------------------
# 清单
# ------------------------------------------------------------------
echo
echo "================ 卸载清单 ================"
# M26:干跑清单标题必须写明未执行,不能让人以为已经删了。
if [ "$DRY_RUN" = 1 ]; then
    echo "将清除（dry-run，未执行）:"
else
    echo "已清除:"
fi
if [ "${#CLEARED[@]}" = 0 ]; then echo "  (无,可能本来就没装)"; else
    for c in "${CLEARED[@]}"; do echo "  - $c"; done
fi
echo "保留了什么:"
if [ "${#KEPT[@]}" = 0 ]; then echo "  (无)"; else
    for k in "${KEPT[@]}"; do echo "  - $k"; done
fi
echo "绝不动的(本来就没碰):"
echo "  - Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置"
if [ "${#FAILED[@]}" != 0 ]; then
    echo "没清掉的(要手工看一眼):"
    for f in "${FAILED[@]}"; do echo "  - $f"; done
    exit 1
fi
echo "=========================================="
echo "卸载完成。"
