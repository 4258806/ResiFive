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
#
# 绝不动:Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置。
# Let's Encrypt 证书默认保留(删之前再问一句)。
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑;
#      在 rn-sjc 上只做 --dry-run 演练,不要真跑(会把面板卸掉)。

# 不用 set -e:每一步都要记成功/失败并继续往下走,最后汇总。
set -uo pipefail

RESIFIVE_DIR="/opt/resifive"
RF_BIN="/usr/local/bin/rf"
PANEL_DIR="/opt/resifive/panel"
PANEL_SERVICE="resifive-panel"
NGINX_CONF="/etc/nginx/conf.d/resifive-panel.conf"
SOFTETHER_DIR="/usr/libexec/softether/vpnclient"
SB_TARGET="/etc/s-box/sb.json"
SB_BACKUP="/etc/s-box/sb.json.yg-backup"
SB_YG_INSTALLER="https://raw.githubusercontent.com/yonggekkk/sing-box-yg/main/sb.sh"
STATE_DIR="${RF_STATE_DIR:-/root/.local/share/resifive}"
# 面板域名只用来拼证书目录。公开仓库里不写真实域名:
# 没设 PANEL_DOMAIN 时,自动找 /var/lib/aimilivpn-acme/ 下的 *_ecc 目录。
PANEL_DOMAIN="${PANEL_DOMAIN:-}"
if [ -n "$PANEL_DOMAIN" ]; then
    CERT_DIR="/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc"
    ACME_CERT_DIR="/root/.acme.sh/${PANEL_DOMAIN}_ecc"
else
    CERT_DIR="$(ls -d /var/lib/aimilivpn-acme/*_ecc 2>/dev/null | head -n 1 || true)"
    ACME_CERT_DIR="$(ls -d /root/.acme.sh/*_ecc 2>/dev/null | head -n 1 || true)"
fi

DRY_RUN=0; YES=0; PURGE=0; REMOVE_SB=0; REMOVE_CERT=0
for a in "$@"; do
    case "$a" in
        --dry-run) DRY_RUN=1 ;;
        --yes) YES=1 ;;
        --purge) PURGE=1 ;;
        --remove-singbox) REMOVE_SB=1 ;;
        --remove-cert) REMOVE_CERT=1 ;;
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

note_cleared() { CLEARED+=("$1"); echo "  已清除: $1"; }
note_kept()    { KEPT+=("$1"); echo "  保留: $1"; }
note_failed()  { FAILED+=("$1"); echo "  !! 没清掉: $1"; }

if [ "$(id -u)" -ne 0 ]; then
    echo "请用 root 跑这个脚本"; exit 1
fi

echo "ResiFive 卸载(对应 install.sh + 面板安装)"
echo "将清除:面板服务与文件、nginx 面板反代、/opt/resifive/、rf 命令、"
echo "        SoftEther 客户端、ResiFive 的 sing-box 配置与 OpenVPN 残留、"
echo "        ResiFive 的 cron。"
echo "绝不动:Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置。"
if [ "$PURGE" = 1 ]; then
    echo "数据目录 ${STATE_DIR} 也会删除(--purge)。"
else
    echo "数据目录 ${STATE_DIR} 默认保留(节点积累库、配置),加 --purge 才删。"
fi
if [ "$REMOVE_SB" = 1 ]; then
    echo "sing-box 会用 sing-box-yg 自带卸载整个删掉(--remove-singbox)。"
else
    echo "sing-box 默认保留,只恢复装 ResiFive 之前的原配置(有备份的话)。"
fi
if [ "$REMOVE_CERT" = 1 ]; then
    echo "Let's Encrypt 证书也会删除(--remove-cert),删之前会再问一句。"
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
        if nginx -t >/dev/null 2>&1; then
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
if [ -d "$RESIFIVE_DIR" ]; then
    run rm -rf "$RESIFIVE_DIR" && note_cleared "程序目录 ${RESIFIVE_DIR}"
else
    echo "  ${RESIFIVE_DIR} 本来就不存在,跳过"
fi

# ------------------------------------------------------------------
# 5. sing-box:恢复原配置,或整个卸掉(按选项)
# ------------------------------------------------------------------
echo "[5/9] 处理 sing-box…"
if [ "$REMOVE_SB" = 1 ]; then
    echo "  用 sing-box-yg 自带卸载(菜单 2)删掉整个 sing-box…"
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] printf '2\\n' | bash <(curl -Ls ${SB_YG_INSTALLER})"
        note_cleared "sing-box(整个删掉)"
    else
        if printf '2\n' | bash <(curl -Ls "$SB_YG_INSTALLER") >/dev/null 2>&1; then
            note_cleared "sing-box(整个删掉,sing-box-yg 自带卸载)"
        else
            note_failed "sing-box 卸载(看一眼 sb 菜单手工卸)"
        fi
    fi
else
    if [ -f "$SB_BACKUP" ]; then
        if [ "$DRY_RUN" = 1 ]; then
            echo "[dry-run] cp ${SB_BACKUP} ${SB_TARGET} && systemctl restart sing-box"
            note_cleared "sing-box 配置已恢复原版(备份 ${SB_BACKUP})"
        else
            if cp "$SB_BACKUP" "$SB_TARGET" && systemctl restart sing-box 2>/dev/null; then
                note_cleared "sing-box 配置已恢复原版(备份 ${SB_BACKUP}),服务已重启"
            else
                note_failed "sing-box 配置恢复(备份在,再手动 cp 一次)"
            fi
        fi
    elif [ -f "$SB_TARGET" ]; then
        echo "  没找到 sing-box-yg 原配置备份,${SB_TARGET} 是 ResiFive 生成的,"
        echo "  暂时不动它(删了 sing-box 就起不来);想重装就跑 sb 菜单 1。"
        note_kept "sing-box 配置 ${SB_TARGET}(无原备份,未动)"
    else
        echo "  sing-box 配置本来就不存在,跳过"
    fi
    note_kept "sing-box 本体(默认保留,只恢复了配置)"
fi

# ------------------------------------------------------------------
# 6. SoftEther 客户端:停服务、删单元、删文件
# ------------------------------------------------------------------
echo "[6/9] 删 SoftEther 客户端…"
# 同上:不用 list-unit-files | grep -q(见第 1 步注释),直接看单元文件。
if [ -f /etc/systemd/system/softether-vpnclient.service ] \
    || systemctl is-active --quiet softether-vpnclient 2>/dev/null; then
    run systemctl stop softether-vpnclient || note_failed "停 SoftEther 服务"
    run systemctl disable softether-vpnclient || note_failed "禁 SoftEther 自启"
    run rm -f /etc/systemd/system/softether-vpnclient.service \
        && note_cleared "SoftEther systemd 单元"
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
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 杀掉残留的 openvpn 进程、删 tun0(如果还留着)"
else
    pkill -f "openvpn --config ${STATE_DIR}/node.ovpn" 2>/dev/null || true
    sleep 1
    if ip link show tun0 >/dev/null 2>&1; then
        ip link delete tun0 2>/dev/null \
            && note_cleared "残留隧道接口 tun0" \
            || note_failed "删 tun0(可能还有别的程序在用)"
    else
        echo "  tun0 本来就不存在,跳过"
    fi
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
    if grep -qi "resifive" "$f" 2>/dev/null; then
        found_cron=1
        run rm -f "$f" && note_cleared "cron 文件 $f"
    fi
done
# 同上:crontab -l | grep -qi 也有 SIGPIPE 问题。先把 crontab 存下来,
# 再用 bash 自身做不区分大小写的子串匹配,不走管道、不调 grep。
CRONTAB_TXT="$(crontab -l 2>/dev/null || true)"
if [[ "${CRONTAB_TXT,,}" == *resifive* ]]; then
    found_cron=1
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] 从 root crontab 删含 resifive 的行"
        note_cleared "root crontab 里的 ResiFive 行"
    else
        crontab -l 2>/dev/null | grep -vi "resifive" | crontab - \
            && note_cleared "root crontab 里的 ResiFive 行" \
            || note_failed "清 root crontab 里的 ResiFive 行"
    fi
fi
[ "$found_cron" = 0 ] && echo "  没找到 ResiFive 的 cron,跳过"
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
    printf "真的要删 Let's Encrypt 证书吗?面板域名以后就不能用 HTTPS 了。 [y/N] "
    read -r ans
    case "$ans" in
        y|Y|yes|YES)
            if [ -n "$CERT_DIR" ] && [ -d "$CERT_DIR" ]; then
                run rm -rf "$CERT_DIR" && note_cleared "证书目录 ${CERT_DIR}"
            fi
            if [ -n "$ACME_CERT_DIR" ] && [ -d "$ACME_CERT_DIR" ]; then
                run rm -rf "$ACME_CERT_DIR" \
                    && note_cleared "acme.sh 证书 ${ACME_CERT_DIR}"
            fi
            ;;
        *) note_kept "Let's Encrypt 证书(你取消了删除)" ;;
    esac
else
    if [ -n "$CERT_DIR" ] && [ -d "$CERT_DIR" ]; then
        note_kept "Let's Encrypt 证书 ${CERT_DIR}(默认保留)"
    else
        echo "  证书目录本来就不存在,跳过"
    fi
fi

# ------------------------------------------------------------------
# 核实:服务不在、文件不在、端口释放
# ------------------------------------------------------------------
echo
echo "核实(服务、文件、端口)…"
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 核实会检查:面板服务不在、文件不在、18081/14443-14447/11801 端口释放"
else
    for svc in resifive-panel softether-vpnclient; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            note_failed "服务 $svc 还在跑"
        fi
    done
    for f in "$PANEL_DIR" "$RESIFIVE_DIR" "$RF_BIN" "$NGINX_CONF" \
             /usr/libexec/softether /etc/systemd/system/resifive-panel.service \
             /etc/systemd/system/softether-vpnclient.service; do
        if [ -e "$f" ]; then
            note_failed "文件还在: $f"
        fi
    done
    for p in 18081 14443 14444 14445 14446 14447 11801; do
        # 不用 grep -q(见第 1 步注释):不带 -q,grep 会读完 ss 的全部输出。
        if ss -ltn 2>/dev/null | grep ":${p} " >/dev/null; then
            echo "  注意:端口 ${p} 还在监听(可能是 sing-box 还在跑,见第 5 步)"
        fi
    done
    echo "  核实完毕"
fi

# ------------------------------------------------------------------
# 清单
# ------------------------------------------------------------------
echo
echo "================ 卸载清单 ================"
echo "已清除:"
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
