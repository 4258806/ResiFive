#!/usr/bin/env bash
# ResiFive 安装脚本 (v0.1)
# 目标:Debian 13 与 Ubuntu 22.04/24.04 都能跑,先判系统再分路装。
# 教训:AimiliVPN 的安装脚本只在 Ubuntu 上装 SoftEther,Debian 上直接
# 跳过,结果 rn-sjc(Debian 13)上全球库一直报"组件未安装"。这里两个
# 系统都覆盖,不会再踩这个坑。
#
# 幂等:每一步先检查装没装,装过就跳过,重复跑不会坏东西。
# 闭源发布:默认下载官方 Release 二进制包 + SHA256 校验后安装,
# 公开仓库不含源码(见 docs/PUBLIC-REPO.md)。只允许安装运行,
# 禁止再分发。五合一用勇哥 sing-box-yg,节点来自 VPNGate。
#
# 用法(在目标机上,需 root)——一条命令全流程:
#   git clone https://github.com/4258806/ResiFive.git && cd ResiFive && bash install.sh
#   装程序 -> 问面板域名 -> 验解析 -> 自动签证书 -> 装面板
#   nginx HTTPS -> 建管理员账号 -> 生成五合一节点并启动 sing-box
#   -> 订阅含 5 节点立即可用(初始 VPS 直连,连隧道后自动切住宅)。
#   前提:面板域名 A 记录已解析到本机公网 IP,80 端口可达。
#   bash install.sh --yes      # 不交互:须带 PANEL_DOMAIN=你的域名
#   PANEL_DOMAIN=panel.example.com bash install.sh --yes  # 全自动
#   bash install.sh --no-panel # 只装程序不装面板(升级/纯命令行)
#   bash install.sh --dry-run  # 只打印每一步会做什么,不执行(M26)
#   bash install.sh --tarball resifive-<版本>-linux-amd64.tar.gz
#                              # 用本地二进制包安装(仍验同目录 .sha256)
#   bash install.sh --source   # 开发模式:从同目录源码 rf.py/singbox.py
#                              # 安装(公开仓库没有源码,仅私有源码仓可用)
# 环境变量:PANEL_DOMAIN 面板域名(非交互必填,交互时可现填),
# 面板 HTTPS 端口固定 9527(不可改);五协议端口可用环境变量预设:
# VLESS_PORT/VMESS_PORT/HYSTERIA2_PORT/TUIC_PORT/ANYTLS_PORT,
# RESIFIVE_VERSION 指定版本,RESIFIVE_RELEASE_BASE 指定
# 下载基址(镜像),RESIFIVE_INSTALL_MODE=binary|source 选模式。
#
# 注意:这个脚本只在目标 VPS 上跑,不要在开发沙箱里跑。
# 本文件在仓库里只做 shell 语法检查(bash -n),不在沙箱执行。

set -euo pipefail

# ------------------------------------------------------------------
# 常量
# ------------------------------------------------------------------
# SoftEther 客户端版本(源码编译用,Debian 路线)。想升级只改这一处。
SOFTETHER_VERSION="v4.44-9807-rtm"
SOFTETHER_DATE="2025.04.16"
SOFTETHER_URL="https://github.com/SoftEtherVPN/SoftEtherVPN_Stable/releases/download/${SOFTETHER_VERSION}/softether-vpnclient-${SOFTETHER_VERSION}-${SOFTETHER_DATE}-linux-x64-64bit.tar.gz"
# H9:SoftEther tarball 同样先验 SHA-256 再解压,失败即停。哈希是
# 2026-12-11 从官方 GitHub Release 资产两次下载算出的同一值(文件
# 8401878 字节,解开是 vpnclient/ 源码树);上游没有为这个二进制包
# 公布 SHA-256(只有源码包的哈希在 FreshPorts 上,是另一个文件),首次
# 在生产机上部署前请再到 softether-download.com 核对一次。
SOFTETHER_SHA256="ec18be1da49dfe6f4e05dfded46206de20a353055de0338a921eaf9a8a7c6fc6"
SOFTETHER_DIR="/usr/libexec/softether/vpnclient"

# H9:sing-box-yg(勇哥五合一)安装器固定到已核实的 commit,不再拉
# GitHub main 最新版(上游被劫持/投毒即 root 执行任意代码)。
# commit beb8aa3(2026-12-04,GitHub API 核实,GPG 签名有效);SHA-256
# 是 2026-12-11 两次独立下载同一 pinned 文件算出的同一值。
# 升级办法:改 SB_YG_COMMIT,重新下载算 SHA-256 填 SB_YG_SHA256。
SB_YG_COMMIT="beb8aa318b3c1d744ac40f7cfe21f0338adb9bc3"
SB_YG_INSTALLER="https://raw.githubusercontent.com/yonggekkk/sing-box-yg/${SB_YG_COMMIT}/sb.sh"
SB_YG_SHA256="cd320dd78be0911ef2aed28f2376a5bc23e0df47b0e7451763ddadf9f2fb11a6"

RESIFIVE_DIR="/opt/resifive"
RF_BIN="/usr/local/bin/rf"
PANEL_BIN="/usr/local/bin/resifive-panel"
# 二进制发布:版本与公开仓库 Release tag 同步(发版时改这一处)。
# 更新检测(面板)同样指向该仓库 Releases。
RESIFIVE_VERSION="${RESIFIVE_VERSION:-0.3.20}"
RESIFIVE_RELEASE_BASE="${RESIFIVE_RELEASE_BASE:-https://github.com/4258806/ResiFive/releases/download}"
INSTALL_MODE="${RESIFIVE_INSTALL_MODE:-binary}"
LOCAL_TARBALL=""

YES=0
ONLY=""
DRY_RUN=0
NO_PANEL=0
PANEL_DOMAIN="${PANEL_DOMAIN:-}"
PANEL_MODE="${PANEL_MODE:-}"  # domain|ip;空=交互二选一/沿用已装
PANEL_HTTPS_PORT=9527  # 面板端口锁定,环境变量也不能改
while [ $# -gt 0 ]; do
    case "$1" in
        --yes) YES=1 ;;
        --no-panel) NO_PANEL=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --only) ONLY="${2:-}"; shift ;;
        --source) INSTALL_MODE="source" ;;
        --binary) INSTALL_MODE="binary" ;;
        --tarball) LOCAL_TARBALL="${2:-}"; INSTALL_MODE="binary"; shift ;;
        *) echo "未知参数: $1"; exit 1 ;;
    esac
    shift
done
case "$INSTALL_MODE" in
    binary|source) ;;
    *) echo "RESIFIVE_INSTALL_MODE 只认 binary/source"; exit 1 ;;
esac
case "$RESIFIVE_VERSION" in
    ''|*[!A-Za-z0-9._-]*) echo "RESIFIVE_VERSION 不合法: $RESIFIVE_VERSION"; exit 1 ;;
esac
# --only 只装一个组件(面板一键安装用):openvpn/softether/singbox。
# 不带 --only 时走原来的全量安装,行为不变。
case "$ONLY" in
    ""|openvpn|softether|singbox) ;;
    *) echo "--only 只认 openvpn/softether/singbox"; exit 1 ;;
esac

# H9:下载后验 SHA-256 的通用帮手。本地已有同名文件时优先用它,
# 但同样要验哈希:对不上就停,不静默回落到下载(可疑文件不值得信任)。
# 用法: fetch_verified <url> <sha256> <本地已有文件路径或空> <下载目标>
fetch_verified() {
    local _url="$1" _sha="$2" _local="$3" _dest="$4"
    if [ -n "$_local" ] && [ -f "$_local" ]; then
        echo "  本地已有文件,先验 SHA-256: $_local"
        if echo "${_sha}  ${_local}" | sha256sum -c - >/dev/null 2>&1; then
            echo "  本地文件校验通过,直接用它"
            cp "$_local" "$_dest"
            return 0
        fi
        echo "本地文件 SHA-256 对不上,拒绝使用: $_local" >&2
        return 1
    fi
    echo "  下载: $_url"
    curl -fsSL --retry 3 --retry-delay 2 --max-time 180 -o "$_dest" "$_url" || {
        echo "下载失败: $_url" >&2
        return 1
    }
    echo "${_sha}  ${_dest}" | sha256sum -c - >/dev/null 2>&1 || {
        echo "SHA-256 校验失败,拒绝使用已下载的文件: $_url" >&2
        return 1
    }
    echo "  SHA-256 校验通过"
}

# ------------------------------------------------------------------
# 前置检查
# ------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    echo "请用 root 跑这个脚本(要装包、写系统目录)"; exit 1
fi

if [ ! -r /etc/os-release ]; then
    echo "找不到 /etc/os-release,判不了系统,退出"; exit 1
fi
# shellcheck disable=SC1091
. /etc/os-release
OS_ID="${ID:-unknown}"
OS_LIKE="${ID_LIKE:-}"
echo "系统: ${PRETTY_NAME:-$OS_ID}"

case "$OS_ID" in
    debian|ubuntu) ;;
    *)
        # ID_LIKE 里带 debian 也认(比如 Linux Mint 之类),否则退出
        case "$OS_LIKE" in
            *debian*) OS_ID="debian" ;;
            *) echo "只支持 Debian / Ubuntu,当前是 $OS_ID,退出"; exit 1 ;;
        esac
        ;;
esac

# ------------------------------------------------------------------
# 工具缺失先说清:下面解析域名/端口/装前检测要用 python3/curl/ss,
# 缺了会误报成"解析失败"或假通过。非 dry-run 时先 apt 补最小依赖
# (python3/curl/iproute2),补不上明确报"工具缺失"退出。
# ------------------------------------------------------------------
_APT_UPDATED=0
bootstrap_min_tools() {
    local _missing="" _t
    for _t in python3 curl ss; do
        command -v "$_t" >/dev/null 2>&1 || _missing="$_missing $_t"
    done
    [ -n "$_missing" ] || return 0
    if [ "$DRY_RUN" = 1 ]; then
        echo "[dry-run] 工具缺失:$_missing(正式安装会先 apt 补 python3/curl/iproute2)"
        return 0
    fi
    echo "工具缺失:$_missing,先 apt 补最小依赖(python3/curl/iproute2)…"
    if ! command -v apt-get >/dev/null 2>&1; then
        echo "错误:工具缺失:$_missing,且没有 apt-get,请手工装好再重跑" >&2
        exit 1
    fi
    apt-get update -qq && _APT_UPDATED=1
    apt-get install -y -qq python3 curl iproute2 || {
        echo "错误:工具缺失且 apt 补装失败:$_missing,请手工装好再重跑" >&2
        exit 1
    }
    for _t in python3 curl ss; do
        command -v "$_t" >/dev/null 2>&1 || {
            echo "错误:工具仍缺失: $_t,装好再重跑" >&2; exit 1; }
    done
    echo "  最小依赖已补齐"
}
bootstrap_min_tools

# ------------------------------------------------------------------
# 面板域名:一条命令全流程的入口。来源优先级:
# PANEL_DOMAIN 环境变量 > 已装面板的 config.json > 交互询问。
# 非交互(--yes 或无 tty)又没给域名:开装前就报错,不装一半才卡。
# --only/--no-panel/--dry-run 不问域名。
# ------------------------------------------------------------------
resolve_panel_domain() {
    case "$PANEL_MODE" in
        ""|domain|ip) ;;
        *) echo "错误:PANEL_MODE 只认 domain/ip: $PANEL_MODE" >&2; exit 1 ;;
    esac
    if [ -n "$ONLY" ] || [ "$NO_PANEL" = 1 ] || [ "$DRY_RUN" = 1 ]; then
        return 0
    fi
    if [ -z "$PANEL_DOMAIN" ] && [ -f /root/.local/share/resifive/config.json ]; then
        PANEL_DOMAIN="$(python3 - <<'PYEOF' 2>/dev/null || true
import json
try:
    cfg = json.load(open("/root/.local/share/resifive/config.json"))
    host = str(cfg.get("panel_domain") or "").split("/")[0]
    print(host.rsplit(":", 1)[0] if ":" in host else host)
except Exception:
    pass
PYEOF
)"
        [ -n "$PANEL_DOMAIN" ] && echo "面板域名(沿用已装配置): $PANEL_DOMAIN"
    fi
    # v0.3.13 安装二选一:1 域名安装(LE 域名证书,现状)
    # 2 IP 安装(LE IP 短期证书 shortlived,160 小时,自动续期;
    # 面板/订阅地址用 IP,证书含 IP SAN,不降级自签)。
    if [ -z "$PANEL_DOMAIN" ] && [ "$PANEL_MODE" = "ip" ]; then
        PANEL_DOMAIN="${PANEL_IP:-}"
        if [ -z "$PANEL_DOMAIN" ]; then
            for _u in "https://api.ipify.org" "https://ifconfig.me/ip" \
                      "https://icanhazip.com"; do
                PANEL_DOMAIN="$(curl -4 -fsS --max-time 8 "$_u" 2>/dev/null | tr -d '[:space:]' || true)"
                case "$PANEL_DOMAIN" in *.*.*.*) break ;; *) PANEL_DOMAIN="" ;; esac
            done
        fi
        [ -n "$PANEL_DOMAIN" ] || { echo "错误:IP 安装查不到本机公网 IP,请 PANEL_MODE=ip PANEL_IP=你的公网IP 重跑" >&2; exit 1; }
    fi
    if [ -z "$PANEL_DOMAIN" ]; then
        if [ "$YES" = 0 ] && [ -t 0 ]; then
            echo "选择安装方式:"
            echo "  1) 域名安装(推荐:先把域名 A 记录解析到本机公网 IP)"
            echo "  2) IP 安装(不用域名:Let's Encrypt IP 短期证书,160 小时自动续期)"
            printf "请输入 1 或 2 [1]: "
            read -r _choice
            if [ "$_choice" = "2" ]; then
                PANEL_MODE="ip"
                printf "请输入本机公网 IP(回车自动检测): "
                read -r PANEL_DOMAIN
                if [ -z "$PANEL_DOMAIN" ]; then
                    for _u in "https://api.ipify.org" "https://ifconfig.me/ip" \
                              "https://icanhazip.com"; do
                        PANEL_DOMAIN="$(curl -4 -fsS --max-time 8 "$_u" 2>/dev/null | tr -d '[:space:]' || true)"
                        case "$PANEL_DOMAIN" in *.*.*.*) break ;; *) PANEL_DOMAIN="" ;; esac
                    done
                fi
            else
                PANEL_MODE="domain"
                printf "请输入面板域名(如 panel.example.com): "
                read -r PANEL_DOMAIN
            fi
        fi
    fi
    if [ -z "$PANEL_DOMAIN" ]; then
        echo "错误:没给面板域名/IP。一条命令全流程二选一:" >&2
        echo "  域名安装: PANEL_DOMAIN=你的域名 bash install.sh --yes" >&2
        echo "  IP 安装:  PANEL_MODE=ip bash install.sh --yes" >&2
        echo "  只装程序不装面板: bash install.sh --no-panel" >&2
        exit 1
    fi
    # IP 形态自动判 IP 安装(沿用已装配置/直接给 IP 都认)
    if printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        PANEL_MODE="ip"
    elif [ -z "$PANEL_MODE" ]; then
        PANEL_MODE="domain"
    fi
    if ! printf '%s' "$PANEL_DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$' \
        || [ "${#PANEL_DOMAIN}" -gt 249 ]; then
        echo "错误:PANEL_DOMAIN 不合法: $PANEL_DOMAIN" >&2
        exit 1
    fi
    case "$PANEL_DOMAIN" in
        *.*) ;;
        *) echo "错误:PANEL_DOMAIN 须是完整域名(含点): $PANEL_DOMAIN" >&2; exit 1 ;;
    esac
    echo "面板地址主机: $PANEL_DOMAIN ($PANEL_MODE 安装,HTTPS 端口固定 $PANEL_HTTPS_PORT)"
}
resolve_panel_domain

# ------------------------------------------------------------------
# 五协议端口:安装时一次性定。环境变量预设 > 已装 ports.json >
# 默认值;交互时逐个问(回车用默认),--yes 不问。校验(v0.3.8):
# 1-65535、五个互不相同、禁面板 9527、SSH 1114、面板内部端口
# 18081 与 TCP 80(证书 HTTP-01+面板跳转;UDP 80 放行)——443/8443
# 等常用端口随意用(Hy2 走 UDP 443、TUIC 走 UDP 8443 是常见选法,
# 旧保留表误拒,用户真机踩过)。系统已被其他程序占用的端口当场
# 提示;交互输错只重问该端口,不整装退出。定好后第 7 步用
# rf ports preset 整套复验落盘,再生成配置与订阅。
# ------------------------------------------------------------------
VLESS_PORT="${VLESS_PORT:-}"
VMESS_PORT="${VMESS_PORT:-}"
HYSTERIA2_PORT="${HYSTERIA2_PORT:-}"
TUIC_PORT="${TUIC_PORT:-}"
ANYTLS_PORT="${ANYTLS_PORT:-}"

# 端口是否已被系统其他程序占用(按协议分 TCP/UDP:Hy2/TUIC 是 UDP,
# 本机 TCP 443 有 nginx 也不挡 UDP 443)。sing-box 自己占的不算
# (重装沿用旧端口,第 7 步会重启它)。ss 不在时用 python3 试绑兜底。
port_in_use() {  # $1=tcp|udp $2=端口;占用返回 0
    local _proto="$1" _port="$2" _flag="-ltnp"
    [ "$_proto" = udp ] && _flag="-lunp"
    if command -v ss >/dev/null 2>&1; then
        ss -H "$_flag" 2>/dev/null | awk -v p="$_port" '
            { n=split($4,a,":"); if (a[n]==p && $0 !~ /"sing-box"/) f=1 }
            END { exit(f?0:1) }'
        return $?
    fi
    python3 - "$_proto" "$_port" <<'PYEOF' 2>/dev/null
import socket, sys
proto, port = sys.argv[1], int(sys.argv[2])
typ = socket.SOCK_DGRAM if proto == "udp" else socket.SOCK_STREAM
s = socket.socket(socket.AF_INET, typ)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s.bind(("0.0.0.0", port))
except OSError:
    sys.exit(0)   # 绑不上=被占用
s.close(); sys.exit(1)
PYEOF
}

# 校验单个端口;不合法把原因打到 stderr 并返回 1(调用方决定重问/退出)。
# $1=显示名 $2=tcp|udp $3=端口 $4=已选端口串 $5=隧道内部端口
check_one_port() {
    local _name="$1" _proto="$2" _port="$3" _seen="$4" _tunnel="$5"
    case "$_port" in
        ''|*[!0-9]*)
            echo "  $_name 端口须是 1-65535 的整数: $_port" >&2; return 1 ;;
    esac
    if [ "$_port" -lt 1 ] || [ "$_port" -gt 65535 ]; then
        echo "  $_name 端口须在 1-65535 之间: $_port" >&2; return 1
    fi
    case "$_port" in
        9527) echo "  $_name 端口 9527 是面板端口(锁定),换一个" >&2; return 1 ;;
        1114) echo "  $_name 端口 1114 是 SSH 端口,换一个" >&2; return 1 ;;
        18081) echo "  $_name 端口 18081 是面板内部端口(nginx 反代到 127.0.0.1:18081),换一个" >&2; return 1 ;;
        80)
            # TCP 80 留给证书 HTTP-01 验证+面板 HTTP 跳转,五协议占了
            # 续期必失败;UDP 80(Hy2/TUIC)不冲突,放行。
            if [ "$_proto" = tcp ]; then
                echo "  $_name 端口 TCP 80 是证书验证/面板跳转端口,换一个(UDP 80 可用)" >&2
                return 1
            fi
            ;;
    esac
    case " $_seen " in
        *" $_port "*)
            echo "  五协议端口不能重复: $_port 已被前面的协议选了,换一个" >&2
            return 1 ;;
    esac
    if [ "$_port" = "$_tunnel" ]; then
        echo "  $_name 端口 $_port 与隧道内部端口冲突,换一个" >&2; return 1
    fi
    if [ "$DRY_RUN" = 0 ] && port_in_use "$_proto" "$_port"; then
        echo "  $_name 端口 $_port 已被系统其他程序占用($_proto),换一个" >&2
        return 1
    fi
    return 0
}

resolve_five_ports() {
    if [ -n "$ONLY" ]; then
        return 0
    fi
    # 已装端口作默认(重装不冲掉用户改过的端口)
    _saved="$(python3 - <<'PYEOF' 2>/dev/null || true
import json
try:
    d = json.load(open("/root/.local/share/resifive/ports.json"))
except Exception:
    d = {}
print(d.get("vless", 19097), d.get("vmess_ws", 2052),
      d.get("hysteria2", 34207), d.get("tuic", 47972),
      d.get("anytls", 61191), d.get("tunnel_socks", 11801))
PYEOF
)"
    set -- $_saved
    _d_vless="${1:-19097}"; _d_vmess="${2:-2052}"
    _d_hy2="${3:-34207}"; _d_tuic="${4:-47972}"
    _d_anytls="${5:-61191}"; _tunnel_port="${6:-11801}"
    [ -n "$VLESS_PORT" ] || VLESS_PORT="$_d_vless"
    [ -n "$VMESS_PORT" ] || VMESS_PORT="$_d_vmess"
    [ -n "$HYSTERIA2_PORT" ] || HYSTERIA2_PORT="$_d_hy2"
    [ -n "$TUIC_PORT" ] || TUIC_PORT="$_d_tuic"
    [ -n "$ANYTLS_PORT" ] || ANYTLS_PORT="$_d_anytls"
    _interactive=0
    if [ "$YES" = 0 ] && [ "$DRY_RUN" = 0 ] && [ -t 0 ]; then
        _interactive=1
        echo "五合一协议端口(回车用默认,443/8443 等常用端口可填;禁 9527/1114/18081/TCP 80,之后面板代理设置里也能改):"
    fi
    _seen=""
    # 逐个定:交互时输错重问该端口;非交互校验不过直接报错退出
    for _spec in "VLESS tcp VLESS_PORT" "VMess_WS tcp VMESS_PORT" \
            "Hysteria2 udp HYSTERIA2_PORT" "TUIC udp TUIC_PORT" \
            "AnyTLS tcp ANYTLS_PORT"; do
        set -- $_spec
        _name="$1"; _proto="$2"; _var="$3"
        _label="${_name/_WS/ WS}"
        while :; do
            if [ "$_interactive" = 1 ]; then
                printf "  %s 端口 [%s]: " "$_label" "${!_var}"
                if ! read -r _in; then
                    echo "错误:输入中断,安装停止" >&2; exit 1
                fi
                [ -n "$_in" ] && printf -v "$_var" '%s' "$_in"
            fi
            if check_one_port "$_label" "$_proto" "${!_var}" \
                    "$_seen" "$_tunnel_port"; then
                break
            fi
            if [ "$_interactive" = 0 ]; then
                echo "错误:五协议端口校验不过(见上),改好环境变量再跑" >&2
                exit 1
            fi
            echo "  重新输入 $_label 端口(回车仍用 ${!_var} 会再次提示):"
        done
        _seen="$_seen ${!_var}"
    done
    echo "五协议端口: VLESS $VLESS_PORT / VMess $VMESS_PORT / Hysteria2 $HYSTERIA2_PORT / TUIC $TUIC_PORT / AnyTLS $ANYTLS_PORT"
}
resolve_five_ports


# ------------------------------------------------------------------
# v0.3.13 装前检测清单 + 失败回滚 + 装完自检:
# 装前:系统/架构/端口占用/公网 IP/80 口,不过不开装;
# 失败:全新装清掉半成品,升级恢复旧版目录,不留半成品;
# 装完:面板 302、五端口监听、订阅 5 节点、证书有效期,
# 全过才报成功。
# ------------------------------------------------------------------
INSTALL_BAK_DIR=""
INSTALL_STARTED=0
_PRE_HAD_RESIFIVE=0; [ -d "$RESIFIVE_DIR" ] && _PRE_HAD_RESIFIVE=1
_PRE_HAD_NGINX_CONF=0; [ -f /etc/nginx/conf.d/resifive-panel.conf ] && _PRE_HAD_NGINX_CONF=1
_PRE_HAD_PANEL_SVC=0; [ -f /etc/systemd/system/resifive-panel.service ] && _PRE_HAD_PANEL_SVC=1

# 装前快照:回滚时恢复 sb.json/ports.json/config.json/nginx conf/
# 面板服务/续期 cron 的装前内容;装前不存在、装中新建的回滚时删掉。
# 快照目录 mktemp 700(含凭证),退出时由统一 EXIT handler 清掉。
_SNAP_DIR=""
_SNAP_FILES=(/etc/s-box/sb.json
             /root/.local/share/resifive/ports.json
             /root/.local/share/resifive/config.json
             /etc/nginx/conf.d/resifive-panel.conf
             /etc/systemd/system/resifive-panel.service
             /etc/cron.d/resifive-cert-renew)
snapshot_install_state() {
    _SNAP_DIR="$(mktemp -d)"
    register_cleanup "$_SNAP_DIR"
    local _i
    for _i in "${!_SNAP_FILES[@]}"; do
        if [ -f "${_SNAP_FILES[$_i]}" ]; then
            cp -a "${_SNAP_FILES[$_i]}" "$_SNAP_DIR/$_i" || true
        fi
    done
}
restore_install_state() {
    [ -n "$_SNAP_DIR" ] && [ -d "$_SNAP_DIR" ] || return 0
    local _i _f _sb_changed=0 _nginx_changed=0
    for _i in "${!_SNAP_FILES[@]}"; do
        _f="${_SNAP_FILES[$_i]}"
        # 先比对再恢复:没被改过的文件不触发 nginx/sing-box 重载
        if [ -f "$_SNAP_DIR/$_i" ] && [ -f "$_f" ] \
            && cmp -s "$_SNAP_DIR/$_i" "$_f"; then
            continue
        fi
        # _SNAP_FILES[0]=sb.json、[3]=nginx conf(见快照清单顺序)
        [ "$_i" = 0 ] && _sb_changed=1
        [ "$_i" = 3 ] && _nginx_changed=1
        if [ -f "$_SNAP_DIR/$_i" ]; then
            mkdir -p "$(dirname "$_f")"
            cp -a "$_SNAP_DIR/$_i" "$_f" || true
        elif [ -e "$_f" ]; then
            rm -f "$_f" || true
        fi
    done
    # 含凭证的三个文件恢复后收紧权限
    for _f in /etc/s-box/sb.json \
              /root/.local/share/resifive/ports.json \
              /root/.local/share/resifive/config.json; do
        [ -f "$_f" ] && chmod 600 "$_f" 2>/dev/null || true
    done
    systemctl daemon-reload 2>/dev/null || true
    # nginx conf 被改过才 reload(配置合法才 reload,不合法不硬起)
    if [ "$_nginx_changed" = 1 ] && command -v nginx >/dev/null 2>&1 \
        && nginx -t >/dev/null 2>&1; then
        systemctl reload nginx 2>/dev/null || true
    fi
    # sb.json 被改过:恢复了就让 sing-box 重载旧配置;删除了就停掉
    # 它,别让它继续跑装失败的新配置/凭证。没改过不动它。
    if [ "$_sb_changed" = 1 ]; then
        # _SNAP_FILES[0] 是 sb.json:快照里有=已恢复旧配置,重载;
        # 快照里没有=装中新建已删除,停掉 sing-box。
        if [ -f "$_SNAP_DIR/0" ]; then
            systemctl try-restart sing-box 2>/dev/null || true
        else
            systemctl stop sing-box 2>/dev/null || true
        fi
    fi
    echo "  已恢复装前配置快照(sb.json/ports.json/config.json/nginx/服务/cron)" >&2
}

rollback_install() {
    local _rc="${1:-1}"
    [ "$INSTALL_STARTED" = 1 ] || return 0
    [ "$_rc" = 0 ] && return 0
    echo "安装失败(退出码 $_rc),回滚不留半成品…" >&2
    systemctl stop resifive-panel 2>/dev/null || true
    if [ -n "$INSTALL_BAK_DIR" ] && [ -d "$INSTALL_BAK_DIR" ]; then
        rm -rf "$RESIFIVE_DIR"
        mv "$INSTALL_BAK_DIR" "$RESIFIVE_DIR"
        ln -sf "$RESIFIVE_DIR/lib/rf/rf" "$RF_BIN" 2>/dev/null || true
        ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" "$PANEL_BIN" 2>/dev/null || true
        restore_install_state
        systemctl start resifive-panel 2>/dev/null || true
        echo "  已恢复旧版 ResiFive" >&2
    elif [ "$_PRE_HAD_RESIFIVE" = 0 ]; then
        rm -rf "$RESIFIVE_DIR"
        rm -f "$RF_BIN" "$PANEL_BIN"
        restore_install_state
        [ "$_PRE_HAD_NGINX_CONF" = 0 ] && rm -f /etc/nginx/conf.d/resifive-panel.conf
        [ "$_PRE_HAD_PANEL_SVC" = 0 ] && rm -f /etc/systemd/system/resifive-panel.service /etc/cron.d/resifive-cert-renew
        systemctl daemon-reload 2>/dev/null || true
        systemctl reload nginx 2>/dev/null || true
        echo "  全新安装半成品已清除(系统依赖包保留)" >&2
    else
        # 升级但还没换入新版就失败:程序目录没动,恢复被改的配置
        # 文件并把面板起回来(旧逻辑这一支什么都不做)。
        restore_install_state
        systemctl start resifive-panel 2>/dev/null || true
        echo "  已恢复装前配置,旧版程序未动" >&2
    fi
}

# 单一 EXIT handler:临时清理+回滚统一走这里。各步骤只
# register_cleanup 登记临时路径,绝不再 trap/trap - EXIT 覆盖
# 回滚(旧逻辑 step_softether 等一 trap 就把 rollback 顶掉,
# 成功路径 trap - EXIT 后失败再也不回滚)。
_CLEANUP_PATHS=()
register_cleanup() { _CLEANUP_PATHS+=("$1"); }
_on_exit() {
    local _rc=$?
    trap - EXIT
    set +e
    local _p
    for _p in "${_CLEANUP_PATHS[@]:-}"; do
        [ -n "$_p" ] && rm -rf -- "$_p"
    done
    if [ "$_rc" -ne 0 ]; then
        rollback_install "$_rc"
    fi
    exit "$_rc"
}
trap _on_exit EXIT

preflight_checklist() {
    [ -n "$ONLY" ] && return 0
    echo "装前检测清单:"
    _fail=0
    for _t in python3 curl ss; do
        if ! command -v "$_t" >/dev/null 2>&1; then
            echo "  [✗] 工具缺失: $_t(装好再重跑,不是解析/端口问题)"
            _fail=1
        fi
    done
    echo "  [✓] 系统: ${PRETTY_NAME:-$OS_ID} ($(uname -m))"
    case "$(uname -m)" in
        x86_64|amd64|aarch64|arm64) ;;
        *) echo "  [✗] 架构不支持: $(uname -m)"; _fail=1 ;;
    esac
    _public=""
    for _u in "https://api.ipify.org" "https://ifconfig.me/ip" "https://icanhazip.com"; do
        _public="$(curl -4 -fsS --max-time 8 "$_u" 2>/dev/null | tr -d '[:space:]' || true)"
        case "$_public" in *.*.*.*) break ;; *) _public="" ;; esac
    done
    if [ -n "$_public" ]; then
        echo "  [✓] 公网 IP: $_public"
    else
        echo "  [!] 公网 IP 查不到(网络受限?),继续但证书环节会真验"
    fi
    if [ "$NO_PANEL" = 0 ]; then
        if [ "$PANEL_MODE" = "ip" ]; then
            if [ -n "$_public" ] && [ "$_public" != "$PANEL_DOMAIN" ]; then
                echo "  [✗] IP 安装填 $PANEL_DOMAIN 与本机公网 IP $_public 不一致"; _fail=1
            else
                echo "  [✓] IP 安装: $PANEL_DOMAIN(LE shortlived 证书)"
            fi
        else
            _resolved="$(python3 - "$PANEL_DOMAIN" <<'PYEOF' 2>/dev/null || true
import socket, sys
try:
    print(" ".join(sorted({i[4][0] for i in socket.getaddrinfo(sys.argv[1], 80, proto=socket.IPPROTO_TCP)})))
except OSError:
    pass
PYEOF
)"
            if [ -z "$_resolved" ]; then
                echo "  [✗] 域名 $PANEL_DOMAIN 解析不到 IP,先加 A 记录"; _fail=1
            elif [ -n "$_public" ]; then
                case " $_resolved " in
                    *" $_public "*) echo "  [✓] 域名解析: $PANEL_DOMAIN -> $_public" ;;
                    *) echo "  [✗] 域名解析到 $_resolved,没指向本机 $_public"; _fail=1 ;;
                esac
            else
                echo "  [✓] 域名解析: $PANEL_DOMAIN -> $_resolved"
            fi
        fi
        # 80 口:被 nginx(自家/已有)占可接受(签证书时临时停),别的程序占不行
        _o80="$(ss -ltnp 2>/dev/null | grep ':80 ' || true)"
        if [ -z "$_o80" ]; then
            echo "  [✓] 80 端口空闲(证书 HTTP-01 可用)"
        elif printf '%s' "$_o80" | grep -q nginx; then
            echo "  [✓] 80 端口由 nginx 占用(签证书时临时停)"
        else
            echo "  [✗] 80 端口被占用: $_o80"; _fail=1
        fi
        _o9527="$(ss -ltnp 2>/dev/null | grep ':9527 ' || true)"
        if [ -z "$_o9527" ] || printf '%s' "$_o9527" | grep -q nginx; then
            echo "  [✓] 面板端口 9527 可用"
        else
            echo "  [✗] 面板端口 9527 被占用: $_o9527"; _fail=1
        fi
    fi
    echo "  [✓] 五协议端口: $VLESS_PORT/$VMESS_PORT/$HYSTERIA2_PORT/$TUIC_PORT/$ANYTLS_PORT(占用已逐个校验)"
    if [ "$_fail" = 1 ]; then
        echo "装前检测未通过,未做任何改动,修好上面 [✗] 再重跑。" >&2
        exit 1
    fi
    echo "装前检测全部通过,开始安装。"
}

final_selfcheck() {
    echo "装完自检:"
    _fail=0
    if [ "$NO_PANEL" = 0 ]; then
        _code="$(curl -k -s -o /dev/null -w '%{http_code}' --max-time 8 \
            --resolve "${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}:127.0.0.1" \
            "https://${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}/" 2>/dev/null || true)"
        case "$_code" in
            200|302) echo "  [✓] 面板可达 HTTP $_code" ;;
            *) echo "  [✗] 面板不可达 HTTP ${_code:-无响应}"; _fail=1 ;;
        esac
        _cert="/var/lib/resifive-acme/${PANEL_DOMAIN}_ecc/fullchain.cer"
        [ -f "$_cert" ] || _cert="/var/lib/aimilivpn-acme/${PANEL_DOMAIN}_ecc/fullchain.cer"
        if [ -f "$_cert" ] && openssl x509 -in "$_cert" -checkend 0 -noout 2>/dev/null; then
            echo "  [✓] 证书有效: $(openssl x509 -in "$_cert" -noout -enddate 2>/dev/null)"
        else
            echo "  [✗] 证书缺失或已过期: $_cert"; _fail=1
        fi
    fi
    for _spec in "VLESS tcp $VLESS_PORT" "VMess tcp $VMESS_PORT" \
            "Hysteria2 udp $HYSTERIA2_PORT" "TUIC udp $TUIC_PORT" \
            "AnyTLS tcp $ANYTLS_PORT"; do
        set -- $_spec
        _flag="-ltn"; [ "$2" = udp ] && _flag="-lun"
        if ss -H "$_flag" 2>/dev/null | awk -v p="$3" '{n=split($4,a,":"); if (a[n]==p) f=1} END {exit(f?0:1)}'; then
            echo "  [✓] $1 $2/$3 监听中"
        else
            echo "  [✗] $1 $2/$3 未监听"; _fail=1
        fi
    done
    _links=0
    [ -f /root/.local/share/resifive/subscription.txt ] && \
        _links="$(grep -c '://' /root/.local/share/resifive/subscription.txt || true)"
    if [ "$_links" = 5 ]; then
        echo "  [✓] 订阅 5 节点"
    else
        echo "  [✗] 订阅节点数 $_links,应为 5"; _fail=1
    fi
    if [ "$_fail" = 1 ]; then
        echo "装完自检未通过,安装不算成功,回滚。" >&2
        exit 1
    fi
    echo "装完自检全部通过。"
}

# M26:干跑只打印计划,不执行任何安装;每行都标 [dry-run] 未执行,
# 绝不能让人以为已经装了。
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 未执行:以下步骤都只打印,不安装任何东西"
    if [ -n "$ONLY" ]; then
        echo "[dry-run] 未执行: 只装组件 $ONLY"
    else
        echo "[dry-run] 未执行: [1/7] 安装基础依赖(openvpn/curl/jq/python3/openssl/nginx)"
        echo "[dry-run] 未执行: [2/7] 安装 SoftEther VPN 客户端(先备份旧配置,下载后验 SHA-256 再编译)"
        echo "[dry-run] 未执行: [3/7] 安装 sing-box(勇哥五合一,固定 commit ${SB_YG_COMMIT},下载后验 SHA-256 再执行)"
        if [ "$INSTALL_MODE" = "source" ]; then
            echo "[dry-run] 未执行: [4/7] 安装 ResiFive(开发模式:同目录源码,先备份 ${RESIFIVE_DIR})"
        elif [ -n "$LOCAL_TARBALL" ]; then
            echo "[dry-run] 未执行: [4/7] 安装 ResiFive 二进制(本地包 ${LOCAL_TARBALL},先验 SHA256,先备份 ${RESIFIVE_DIR})"
        else
            echo "[dry-run] 未执行: [4/7] 安装 ResiFive 二进制(下载 Release v${RESIFIVE_VERSION} 并验 SHA256,先备份 ${RESIFIVE_DIR})"
        fi
        echo "[dry-run] 未执行: [5/7] 检查(openvpn/python3/rf/vpnclient)"
        if [ "$NO_PANEL" = 1 ]; then
            echo "[dry-run] 未执行: [6/7] 面板(--no-panel,跳过)"
        else
            echo "[dry-run] 未执行: [6/7] 装面板(问域名/验解析/自动签证书/nginx HTTPS/建管理员账号/输出地址账号)"
        fi
        echo "[dry-run] 未执行: 装前检测清单/失败回滚/装完自检"
        echo "[dry-run] 未执行: [7/7] 按所选五协议端口生成节点并启动 sing-box(初始直连/订阅 5 节点立即可用/连隧道自动切住宅)"
    fi
    exit 0
fi

# ------------------------------------------------------------------
# 基础依赖(两个系统一样,都用 apt)
# ------------------------------------------------------------------
step_base_deps() {
echo "[1/7] 安装基础依赖(openvpn/curl/jq/python3/openssl/nginx)…"
# L15:apt-get update 失败不再用 || true 掩盖(set -e 下直接报错退出,
# 否则后续 apt-get install 会在陈旧/损坏的源上装,错因更难查)。
[ "${_APT_UPDATED:-0}" = 1 ] || apt-get update -qq
DEPS="openvpn curl jq python3 python3-venv openssl iproute2 iptables \
      ca-certificates wget unzip procps psmisc dnsutils iputils-ping \
      nginx socat git"
# shellcheck disable=SC2086
apt-get install -y $DEPS || apt-get install -y --fix-missing $DEPS
}

# ------------------------------------------------------------------
# SoftEther 客户端:Ubuntu 走 apt,Debian 走源码编译(仓库里没有这个包)
# ------------------------------------------------------------------
step_softether() {
echo "[2/7] 安装 SoftEther VPN 客户端(全球库 SSL-VPN 节点用)…"
if command -v vpnclient >/dev/null 2>&1 || [ -x "${SOFTETHER_DIR}/vpnclient" ]; then
    echo "  SoftEther 客户端已装,跳过"
else
    if [ "$OS_ID" = "ubuntu" ]; then
        echo "  Ubuntu 路线:apt 安装 softether-vpnclient"
        apt-get install -y softether-vpnclient softether-vpncmd || {
            echo "  apt 装失败,改走源码编译路线"
            OS_ID="debian"  # 跌回源码路线,下面接着走
        }
    fi
    if [ "$OS_ID" = "debian" ]; then
        echo "  Debian 路线:下载源码编译(仓库里没有这个包)"
        # L15:build-essential 是编译必需,装不上不再 || true 掩盖,
        # 否则 make 失败时错因难查;set -e 下直接报错退出。
        apt-get install -y build-essential
        TMPD="$(mktemp -d)"
        register_cleanup "$TMPD"
        cd "$TMPD"
        # H9:curl 加 --fail --retry,下载后验 SHA-256 再解压,失败即停
        # (set -e 下 fetch_verified 返回非零直接退出)。
        # 本地已校验的副本优先:脚本同目录下放一份 se-client.tar.gz 即可离线装。
        _se_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        fetch_verified "$SOFTETHER_URL" "$SOFTETHER_SHA256" \
            "${_se_dir}/se-client.tar.gz" "$TMPD/se-client.tar.gz"
        tar xzf "$TMPD/se-client.tar.gz"
        cd vpnclient
        # make 会问一次许可协议,答 1 同意
        printf '1\n' | make
        mkdir -p "$SOFTETHER_DIR"
        cp vpnclient vpncmd hamcore.se2 "$SOFTETHER_DIR/"
        cat > /etc/systemd/system/softether-vpnclient.service <<'EOF'
[Unit]
Description=SoftEther VPN Client
After=network.target

[Service]
Type=forking
ExecStart=/usr/libexec/softether/vpnclient/vpnclient start
ExecStop=/usr/libexec/softether/vpnclient/vpnclient stop
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable softether-vpnclient
        systemctl start softether-vpnclient
        cd /
        rm -rf "$TMPD"
        echo "  SoftEther 客户端已装好并启动"
    fi
fi
}

# ------------------------------------------------------------------
# sing-box:调勇哥的 sing-box-yg 安装器(固定 commit,先验 SHA-256 再执行)
# ------------------------------------------------------------------
# 真查 sing-box 内核:二进制存在、可执行、且 version 能跑。
# 教训(v0.3.9):清机删了 /etc/s-box 内核但 sb 命令还在,只看 sb
# 就跳过,第 7 步才发现内核没了。sb 在 != 内核在。
singbox_kernel_ok() {
    local _bin
    for _bin in /etc/s-box/sing-box /usr/local/bin/sing-box /usr/bin/sing-box; do
        if [ -x "$_bin" ] && "$_bin" version >/dev/null 2>&1; then
            echo "$_bin"
            return 0
        fi
    done
    return 1
}

step_singbox() {
echo "[3/7] 安装 sing-box(勇哥五合一)…"
if _kernel="$(singbox_kernel_ok)"; then
    echo "  sing-box 内核已装且可运行: $_kernel,跳过安装"
else
    if command -v sb >/dev/null 2>&1; then
        echo "  sb 命令在但 sing-box 内核缺失/跑不起来,重新装内核"
    fi
    # M25:五合一安装器会覆盖 /etc/s-box/sb.json,先打带时间戳的备份,
    # 装坏了能回滚。备份保留在 /etc/s-box/ 下,不自动删。
    if [ -f /etc/s-box/sb.json ]; then
        _sb_bak="/etc/s-box/sb.json.resifive-bak-$(date +%Y%m%d-%H%M%S)"
        cp /etc/s-box/sb.json "$_sb_bak" && echo "  已备份旧 sing-box 配置: $_sb_bak"
    fi
    echo "  调 sing-box-yg 安装器(装完它会装好 sing-box 内核 + sb 管理命令)"
    # H9:先下载固定 commit 的安装器、验 SHA-256,再执行,绝不 bash <(curl)。
    # 本地已校验的副本优先:脚本同目录下放一份 sb.sh(须与 SB_YG_SHA256 对得上)。
    _sb_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    _sb_file="$(mktemp)"
    register_cleanup "$_sb_file"
    fetch_verified "$SB_YG_INSTALLER" "$SB_YG_SHA256" \
        "${_sb_dir}/sb.sh" "$_sb_file"
    # 教训:sing-box-yg 安装器先出主菜单,不是直接装。只给回车会在菜单
    # 上空输入直接退出。v0.3.7 起一律自动喂:1 安装、回车(开端口)、回车
    # (最新内核)、回车(自签证书)、回车(随机端口)、0 退出,多给两个
    # 回车防备中间有额外提示——一条命令走通,不让用户在菜单里选。
    # 它生成的随机端口配置随后会被第 7 步的 ResiFive 五合一配置覆盖。
    echo "  自动选 1 安装,全部默认(最新内核/自签证书/随机端口),装完退出"
    printf '1\n\n\n\n\n0\n\n\n' | bash "$_sb_file"
    rm -f "$_sb_file"
    if ! _kernel="$(singbox_kernel_ok)"; then
        echo "错误:五合一脚本跑完 sing-box 内核仍缺失/跑不起来,安装未完成" >&2
        exit 1
    fi
    echo "  sing-box 内核已装且可运行: $_kernel"
fi
}

# ------------------------------------------------------------------
# ResiFive 本体:默认二进制模式(下载 Release 包 + SHA256 校验),
# --source 开发模式才从同目录源码装。装到 /opt/resifive,
# rf / resifive-panel 命令链到 /usr/local/bin。
# ------------------------------------------------------------------
# v0.3.11:覆盖升级绝不 cp 覆盖正在运行的面板二进制(Text file busy,
# rn-sjc v0.3.10 升级实测)。新版先组装到同文件系统的 .new- 临时目录,
# 停面板后 rename 原子换入:旧目录 rename 成 .bak- 备份,新目录
# rename 到位;任一步失败都把旧目录 rename 回来并恢复面板服务。
_PANEL_WAS_ACTIVE=0
stop_panel_for_upgrade() {
    _PANEL_WAS_ACTIVE=0
    if command -v systemctl >/dev/null 2>&1 \
        && systemctl is-active --quiet resifive-panel 2>/dev/null; then
        _PANEL_WAS_ACTIVE=1
        echo "  覆盖升级:先停面板服务 resifive-panel"
        systemctl stop resifive-panel
    fi
}
restart_panel_after_upgrade() {
    if [ "$_PANEL_WAS_ACTIVE" = 1 ]; then
        systemctl start resifive-panel
    fi
}
# 用法: atomic_swap_resifive <已组装好的新目录> <binary|source>
atomic_swap_resifive() {
    local _new="$1" _mode="$2" _bak="" _failed=""
    printf '%s\n' "$_mode" > "$_new/.install-mode"
    stop_panel_for_upgrade
    if [ -d "$RESIFIVE_DIR" ]; then
        _bak="${RESIFIVE_DIR}.bak-$(date +%Y%m%d-%H%M%S)-$$-$RANDOM"
        if ! mv "$RESIFIVE_DIR" "$_bak"; then
            echo "错误:旧版目录挪不开,升级中止,恢复面板服务" >&2
            restart_panel_after_upgrade || true
            rm -rf "$_new"
            return 1
        fi
        echo "  已备份旧版 ResiFive: $_bak (回滚: rm -rf $RESIFIVE_DIR && mv $_bak $RESIFIVE_DIR)"
        INSTALL_BAK_DIR="$_bak"
    fi
    if ! mv "$_new" "$RESIFIVE_DIR"; then
        echo "错误:新版目录换入失败,回滚旧版并恢复面板服务" >&2
        [ -n "$_bak" ] && mv "$_bak" "$RESIFIVE_DIR"
        restart_panel_after_upgrade || true
        return 1
    fi
    if [ "$_mode" = binary ]; then
        ln -sf "$RESIFIVE_DIR/lib/rf/rf" "$RF_BIN"
        ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" "$PANEL_BIN"
    else
        ln -sf "$RESIFIVE_DIR/rf.py" "$RF_BIN"
    fi
    if [ "$_PANEL_WAS_ACTIVE" = 1 ] \
        && ! systemctl start resifive-panel; then
        echo "错误:新版面板起不来,回滚旧版并恢复面板服务" >&2
        _failed="${RESIFIVE_DIR}.failed-$(date +%Y%m%d-%H%M%S)-$$-$RANDOM"
        mv "$RESIFIVE_DIR" "$_failed" || true
        [ -n "$_bak" ] && mv "$_bak" "$RESIFIVE_DIR"
        if [ "$_mode" = binary ]; then
            ln -sf "$RESIFIVE_DIR/lib/rf/rf" "$RF_BIN"
            ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" "$PANEL_BIN"
        else
            ln -sf "$RESIFIVE_DIR/rf.py" "$RF_BIN"
        fi
        systemctl start resifive-panel || true
        echo "  新版已挪到 $_failed,旧版已恢复" >&2
        return 1
    fi
}

step_resifive_source() {
    echo "[4/7] 安装 ResiFive(开发模式:源码)…"
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ ! -f "$SCRIPT_DIR/rf.py" ] || [ ! -f "$SCRIPT_DIR/singbox.py" ]; then
        echo "开发模式需要同目录有 rf.py / singbox.py(公开仓库不含源码)" >&2
        echo "正式安装请去掉 --source,走二进制模式" >&2
        exit 1
    fi
    # 教训:如果脚本就在 /opt/resifive 里跑,源和目标是同一目录,
    # 原子换入会把正在跑的脚本目录挪走——这种跑法跳过本体替换。
    if [ "$SCRIPT_DIR" = "$RESIFIVE_DIR" ]; then
        echo "  脚本就在 $RESIFIVE_DIR 里跑,跳过本体替换"
        chmod +x "$RESIFIVE_DIR/rf.py" "$RESIFIVE_DIR/singbox.py"
        ln -sf "$RESIFIVE_DIR/rf.py" "$RF_BIN"
        printf 'source\n' > "$RESIFIVE_DIR/.install-mode"
        echo "  已装好(开发模式),命令: rf"
        return 0
    fi
    mkdir -p "$(dirname "$RESIFIVE_DIR")"
    _new="$(mktemp -d "${RESIFIVE_DIR}.new-XXXXXX")"
    cp "$SCRIPT_DIR/rf.py" "$SCRIPT_DIR/singbox.py" "$_new/"
    if [ -d "$SCRIPT_DIR/panel" ]; then
        mkdir -p "$_new/panel"
        cp "$SCRIPT_DIR/panel/panel.py" \
           "$SCRIPT_DIR/panel/setup_auth.py" \
           "$SCRIPT_DIR/panel/install-panel.sh" \
           "$_new/panel/" 2>/dev/null || true
        [ -f "$SCRIPT_DIR/panel/cert-renew.sh" ] && \
            cp "$SCRIPT_DIR/panel/cert-renew.sh" "$_new/panel/"
        [ -f "$SCRIPT_DIR/panel/updater.sh" ] && \
            cp "$SCRIPT_DIR/panel/updater.sh" "$_new/panel/"
        cp -a "$SCRIPT_DIR/panel/static" "$_new/panel/static"
    fi
    cp "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/uninstall.sh" \
       "$_new/" 2>/dev/null || true
    chmod +x "$_new/rf.py" "$_new/singbox.py"
    atomic_swap_resifive "$_new" source
    echo "  已装好(开发模式),命令: rf"
}

step_resifive_binary() {
    echo "[4/7] 安装 ResiFive 二进制(v${RESIFIVE_VERSION})…"
    case "$(uname -m)" in
        x86_64|amd64) _arch="amd64" ;;
        aarch64|arm64) _arch="arm64" ;;
        *) echo "不支持的架构: $(uname -m)(Release 只发 amd64/arm64)" >&2
           exit 1 ;;
    esac
    _pkg="resifive-${RESIFIVE_VERSION}-linux-${_arch}.tar.gz"
    _tmpd="$(mktemp -d)"
    register_cleanup "$_tmpd"
    if [ -n "$LOCAL_TARBALL" ]; then
        # 本地包:仍验 SHA256(同目录 .sha256 或 RESIFIVE_SHA256 环境变量)
        if [ ! -f "$LOCAL_TARBALL" ]; then
            echo "本地包不存在: $LOCAL_TARBALL" >&2; exit 1
        fi
        cp "$LOCAL_TARBALL" "$_tmpd/$_pkg"
        if [ -n "${RESIFIVE_SHA256:-}" ]; then
            echo "${RESIFIVE_SHA256}  $_tmpd/$_pkg" | sha256sum -c - >/dev/null \
                || { echo "SHA256 校验失败,拒绝安装" >&2; exit 1; }
        elif [ -f "${LOCAL_TARBALL}.sha256" ]; then
            _expect="$(awk '{print $1}' "${LOCAL_TARBALL}.sha256")"
            echo "${_expect}  $_tmpd/$_pkg" | sha256sum -c - >/dev/null \
                || { echo "SHA256 校验失败,拒绝安装" >&2; exit 1; }
        else
            echo "本地包旁没有 .sha256,也没设 RESIFIVE_SHA256,拒绝无校验安装" >&2
            exit 1
        fi
        echo "  本地包 SHA256 校验通过"
    else
        _base="${RESIFIVE_RELEASE_BASE}/v${RESIFIVE_VERSION}"
        echo "  下载: ${_base}/${_pkg}"
        curl -fsSL --retry 3 --retry-delay 2 --max-time 300 \
            -o "$_tmpd/$_pkg" "${_base}/${_pkg}" || {
            echo "下载失败。确认 Release v${RESIFIVE_VERSION} 已发布," >&2
            echo "或用 --tarball 指本地包、RESIFIVE_VERSION 指定版本" >&2
            exit 1
        }
        curl -fsSL --retry 3 --retry-delay 2 --max-time 60 \
            -o "$_tmpd/$_pkg.sha256" "${_base}/${_pkg}.sha256" || {
            echo "校验文件下载失败,拒绝无校验安装" >&2; exit 1
        }
        _expect="$(awk '{print $1}' "$_tmpd/$_pkg.sha256")"
        case "$_expect" in
            [0-9a-f][0-9a-f]*)
                [ "${#_expect}" = 64 ] || {
                    echo "校验文件格式不对,拒绝安装" >&2; exit 1; } ;;
            *) echo "校验文件格式不对,拒绝安装" >&2; exit 1 ;;
        esac
        echo "${_expect}  $_tmpd/$_pkg" | sha256sum -c - >/dev/null || {
            echo "SHA256 校验失败,拒绝安装已下载的包" >&2; exit 1
        }
        echo "  SHA256 校验通过"
    fi
    # 解包前逐项查路径:绝对路径 / .. 穿越条目一律拒绝
    if tar -tzf "$_tmpd/$_pkg" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
        echo "包内含不安全路径,拒绝安装" >&2; exit 1
    fi
    # 只允许普通文件/目录:链接可指到包外(cp -a 跟随即写出安装
    # 目录),设备/FIFO 条目 root 解包会建特殊文件,一律拒绝。
    if tar -tvzf "$_tmpd/$_pkg" | grep -Eq '^[^d-]'; then
        echo "包内含链接/设备等非普通文件条目,拒绝安装" >&2; exit 1
    fi
    mkdir -p "$_tmpd/stage"
    tar -xzf "$_tmpd/$_pkg" -C "$_tmpd/stage" --no-same-owner
    for _need in lib/rf/rf lib/panel/resifive-panel \
                 panel/static/index.html panel/install-panel.sh panel/updater.sh; do
        if [ ! -e "$_tmpd/stage/$_need" ]; then
            echo "包不完整,缺 $_need,拒绝安装" >&2; exit 1
        fi
    done
    if find "$_tmpd/stage" -name '*.py' -print | grep -q .; then
        echo "包内含 .py 源码,与闭源发布不符,拒绝安装" >&2; exit 1
    fi
    # 新版组装到 /opt 同文件系统临时目录再 rename 换入,绝不 cp
    # 覆盖运行中的 resifive-panel 二进制(Text file busy)。
    mkdir -p "$(dirname "$RESIFIVE_DIR")"
    _new="$(mktemp -d "${RESIFIVE_DIR}.new-XXXXXX")"
    cp -a "$_tmpd/stage/." "$_new/"
    chmod +x "$_new/lib/rf/rf" "$_new/lib/panel/resifive-panel"
    atomic_swap_resifive "$_new" binary
    rm -rf "$_tmpd"
    echo "  已装好(二进制模式),命令: rf / resifive-panel"
}

step_resifive() {
    if [ "$INSTALL_MODE" = "source" ]; then
        step_resifive_source
    else
        step_resifive_binary
    fi
}

# ------------------------------------------------------------------
# 收尾检查
# ------------------------------------------------------------------
step_check() {
echo "[5/7] 检查…"
for c in openvpn python3 rf; do
    if command -v "$c" >/dev/null 2>&1; then
        echo "  $c: OK ($(command -v "$c"))"
    else
        echo "  $c: 缺失!"; exit 1
    fi
done
# 真跑一次 --version,不是只看命令存在(二进制坏了在这里就暴露)
rf --version || { echo "  rf 跑不起来,安装未完成"; exit 1; }
if [ -x "${SOFTETHER_DIR}/vpnclient" ] || command -v vpnclient >/dev/null 2>&1; then
    echo "  vpnclient: OK"
else
    echo "  vpnclient: 缺失(全球库 SSL-VPN 用不了,OpenVPN 节点不受影响)"
fi
}

# ------------------------------------------------------------------
# 面板:验解析 -> 自动签证书 -> nginx HTTPS -> 建管理员账号,
# 全在 panel/install-panel.sh 里;这里传域名并做登录页可达验证。
# ------------------------------------------------------------------
step_panel() {
    echo "[6/7] 装面板(验解析/自动签证书/nginx HTTPS/建管理员账号)…"
    if [ ! -f "$RESIFIVE_DIR/panel/install-panel.sh" ]; then
        echo "错误:找不到 $RESIFIVE_DIR/panel/install-panel.sh,面板没装上" >&2
        exit 1
    fi
    PANEL_DOMAIN="$PANEL_DOMAIN" PANEL_MODE="$PANEL_MODE" PANEL_HTTPS_PORT="$PANEL_HTTPS_PORT" \
        bash "$RESIFIVE_DIR/panel/install-panel.sh"
    # 真验登录页可达(本机解析直连,不只看服务 active)
    _code=""
    for _i in 1 2 3 4 5; do
        _code="$(curl -k -s -o /dev/null -w '%{http_code}' --max-time 8 \
            --resolve "${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}:127.0.0.1" \
            "https://${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}/" 2>/dev/null || true)"
        case "$_code" in 200|302) break ;; esac
        sleep 2
    done
    case "$_code" in
        200|302) echo "  面板登录页可达(HTTP $_code)" ;;
        *)
            echo "错误:面板登录页不可达(HTTP ${_code:-无响应})" >&2
            echo "看日志: journalctl -u resifive-panel -n 50; nginx -t" >&2
            exit 1
            ;;
    esac
}

# ------------------------------------------------------------------
# 五合一就绪(v0.3.7):装完立刻生成节点配置、启动 sing-box、重写
# 订阅,订阅含 5 节点立即可用,不等用户先连隧道。初始出口:
# 全新装(配置里没选过出口)默认 VPS 直连,节点马上能用;面板里
# 连上住宅隧道后自动切自有出口。重装时用户已选的出口原样保留。
# ------------------------------------------------------------------
step_fivein1() {
    echo "[7/7] 生成五合一节点并启动 sing-box…"
    if ! singbox_kernel_ok >/dev/null; then
        echo "错误:sing-box 内核没装上(五合一脚本没装成功),安装未完成" >&2
        exit 1
    fi
    _exit_set="$(python3 - <<'PYEOF' 2>/dev/null || echo unset
import json
try:
    cfg = json.load(open("/root/.local/share/resifive/config.json"))
except Exception:
    cfg = {}
print("set" if cfg.get("exit_source") in ("external", "own", "direct")
      or cfg.get("exit_mode") in ("tunnel", "direct") else "unset")
PYEOF
)"
    if [ "$_exit_set" != "set" ]; then
        echo "  全新安装:初始出口设为 VPS 直连(连住宅隧道后自动切住宅)"
        rf exit direct
    else
        echo "  沿用已选出口,不改动"
    fi
    rf ports preset "vless=$VLESS_PORT" "vmess_ws=$VMESS_PORT" \
        "hysteria2=$HYSTERIA2_PORT" "tuic=$TUIC_PORT" \
        "anytls=$ANYTLS_PORT" || {
        echo "错误:五协议端口校验/落盘失败,安装未完成" >&2; exit 1; }
    if ! rf singbox --apply; then
        echo "错误:五合一配置生成/启动失败,安装未完成" >&2
        echo "看日志: journalctl -u sing-box -n 50" >&2
        exit 1
    fi
    if ! systemctl is-active --quiet sing-box; then
        echo "错误:sing-box 没跑起来,安装未完成" >&2
        echo "看日志: journalctl -u sing-box -n 50" >&2
        exit 1
    fi
    _sub="/root/.local/share/resifive/subscription.txt"
    _links=0
    [ -f "$_sub" ] && _links="$(grep -c '://' "$_sub" || true)"
    if [ "$_links" != "5" ]; then
        echo "错误:订阅节点数是 ${_links},应为 5,安装未完成" >&2
        exit 1
    fi
    echo "  sing-box 已启动,订阅已生成:5 个节点立即可用"
}

# --only 只装一个组件就退出(面板一键安装用);否则走全量安装。
if [ -n "$ONLY" ]; then
    case "$ONLY" in
        openvpn) step_base_deps ;;
        softether) step_softether ;;
        singbox) step_singbox ;;
    esac
    echo "已装好 $ONLY"
    exit 0
fi
preflight_checklist
snapshot_install_state
INSTALL_STARTED=1
step_base_deps
step_softether
step_singbox
step_resifive
step_check
if [ "$NO_PANEL" = 1 ]; then
    echo "[6/7] 面板:--no-panel,跳过"
else
    step_panel
fi
step_fivein1
final_selfcheck
INSTALL_STARTED=0

echo
echo "================ 安装完成 ================"
if [ "$NO_PANEL" = 1 ]; then
    echo "程序已装好(未装面板)。装面板:"
    echo "  PANEL_DOMAIN=你的域名 bash /opt/resifive/panel/install-panel.sh"
else
    echo "面板地址: https://${PANEL_DOMAIN}:${PANEL_HTTPS_PORT}/"
    echo "管理员账号: admin"
    echo "管理员密码: 见上面 [6/7] 里只打印一次的那串(已装过则沿用旧密码)"
fi
echo "=========================================="
echo
echo "功能说明:"
echo "  订阅: 面板右上角 管理员 -> 代理设置,复制订阅地址填到客户端"
echo "        (5 节点立即可用;初始出口 VPS 直连)"
echo "        只用面板这套 HTTPS token 订阅;sb 菜单里那套订阅不用管"
echo "  出口: 面板节点页挑住宅节点点「切换」连上,出口自动切住宅 IP;"
echo "        详情卡三态按钮可切 自有隧道 / 外部隧道 / VPS 直连"
echo "  五合一端口: VLESS ${VLESS_PORT} / VMess ${VMESS_PORT} / Hysteria2 ${HYSTERIA2_PORT} / TUIC ${TUIC_PORT} / AnyTLS ${ANYTLS_PORT}"
echo "        (面板 代理设置 里可改,改完自动同步订阅)"
echo "  升级: 面板顶栏版本号有红点+「有新版」标识时,点开一键升级"
echo
echo "快捷命令:"
echo "  sb                五合一(sing-box-yg)管理菜单"
echo "  rf status         看当前隧道/出口状态"
echo "  rf connect        连最优住宅节点    rf disconnect  断开隧道"
echo "  rf list           列候选节点        rf nodes       积累库统计"
echo "  rf exit           看/切出口         rf ports       看/改五合一端口"
echo "  rf sub            看订阅地址        rf selftest    离线自测"
echo "  rf --help         全部子命令"
echo
echo "卸载(删净面板+五合一,不留残留):"
echo "  bash /opt/resifive/uninstall.sh --all --yes"
echo "  或面板 管理员 -> 检测更新 -> 一键卸载全部(输入 UNINSTALL 确认)"
