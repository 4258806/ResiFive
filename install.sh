#!/usr/bin/env bash
# ResiFive 安装脚本 (v0.1)
# 目标:Debian 13 与 Ubuntu 22.04/24.04 都能跑,先判系统再分路装。
# 教训:AimiliVPN 的安装脚本只在 Ubuntu 上装 SoftEther,Debian 上直接
# 跳过,结果 rn-sjc(Debian 13)上全球库一直报"组件未安装"。这里两个
# 系统都覆盖,不会再踩这个坑。
#
# 幂等:每一步先检查装没装,装过就跳过,重复跑不会坏东西。
# 用法(在目标机上,需 root):
#   bash install.sh            # 交互安装(sing-box-yg 菜单选 1,之后四个提示都回车用默认)
#   bash install.sh --yes      # 不交互:sing-box-yg 自动选 1 安装、全部默认(最新内核/自签证书/随机端口)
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
SOFTETHER_DIR="/usr/libexec/softether/vpnclient"

# sing-box-yg(勇哥五合一)安装器,每次都从 GitHub 主分支拉最新版。
SB_YG_INSTALLER="https://raw.githubusercontent.com/yonggekkk/sing-box-yg/main/sb.sh"

RESIFIVE_DIR="/opt/resifive"
RF_BIN="/usr/local/bin/rf"

YES=0
ONLY=""
while [ $# -gt 0 ]; do
    case "$1" in
        --yes) YES=1 ;;
        --only) ONLY="${2:-}"; shift ;;
        *) echo "未知参数: $1"; exit 1 ;;
    esac
    shift
done
# --only 只装一个组件(面板一键安装用):openvpn/softether/singbox。
# 不带 --only 时走原来的全量安装,行为不变。
case "$ONLY" in
    ""|openvpn|softether|singbox) ;;
    *) echo "--only 只认 openvpn/softether/singbox"; exit 1 ;;
esac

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
# 基础依赖(两个系统一样,都用 apt)
# ------------------------------------------------------------------
step_base_deps() {
echo "[1/5] 安装基础依赖(openvpn/curl/jq/python3/openssl)…"
apt-get update -qq || true
DEPS="openvpn curl jq python3 python3-venv openssl iproute2 iptables \
      ca-certificates wget unzip procps psmisc dnsutils iputils-ping"
# shellcheck disable=SC2086
apt-get install -y $DEPS || apt-get install -y --fix-missing $DEPS
}

# ------------------------------------------------------------------
# SoftEther 客户端:Ubuntu 走 apt,Debian 走源码编译(仓库里没有这个包)
# ------------------------------------------------------------------
step_softether() {
echo "[2/5] 安装 SoftEther VPN 客户端(全球库 SSL-VPN 节点用)…"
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
        apt-get install -y build-essential || true
        TMPD="$(mktemp -d)"
        trap 'rm -rf "$TMPD"' EXIT
        cd "$TMPD"
        curl -sL --max-time 180 -o se-client.tar.gz "$SOFTETHER_URL"
        tar xzf se-client.tar.gz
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
        trap - EXIT
        rm -rf "$TMPD"
        echo "  SoftEther 客户端已装好并启动"
    fi
fi
}

# ------------------------------------------------------------------
# sing-box:调勇哥的 sing-box-yg 安装器(永远拉 GitHub 主分支最新版)
# ------------------------------------------------------------------
step_singbox() {
echo "[3/5] 安装 sing-box(勇哥五合一)…"
if command -v sb >/dev/null 2>&1; then
    echo "  sb 已装,跳过安装;想更新在菜单里选 7(脚本)/8(内核)"
else
    echo "  调 sing-box-yg 安装器(装完它会装好 sing-box 内核 + sb 管理命令)"
    if [ "$YES" = 1 ]; then
        # 教训:sing-box-yg 安装器先出主菜单,不是直接装。只给回车会在菜单
        # 上空输入直接退出。--yes 时按顺序喂:1 安装、回车(开端口)、回车
        # (最新内核)、回车(自签证书)、回车(随机端口)、0 退出,多给两个
        # 回车防备中间有额外提示。
        echo "  --yes 模式:自动选 1 安装,全部默认(最新内核/自签证书/随机端口),装完退出"
        printf '1\n\n\n\n\n0\n\n\n' | bash <(curl -Ls "$SB_YG_INSTALLER")
    else
        echo "  交互式:菜单选 1 安装,之后四个提示都直接回车用默认即可"
        bash <(curl -Ls "$SB_YG_INSTALLER")
    fi
fi
}

# ------------------------------------------------------------------
# ResiFive 本体:rf.py + singbox.py 装到 /opt/resifive,命令链到 rf
# ------------------------------------------------------------------
step_resifive() {
echo "[4/5] 安装 ResiFive 命令行工具…"
# 脚本同目录下的 rf.py / singbox.py 一起拷过去(仓库里就是这两个文件)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$RESIFIVE_DIR"
# 教训:如果脚本就在 /opt/resifive 里跑(先拷过去再装),源和目标是同一
# 个文件,cp 会报错退出。先判是不是同一目录,是就跳过 cp。
if [ "$SCRIPT_DIR" != "$RESIFIVE_DIR" ]; then
    cp "$SCRIPT_DIR/rf.py" "$SCRIPT_DIR/singbox.py" "$RESIFIVE_DIR/"
fi
chmod +x "$RESIFIVE_DIR/rf.py" "$RESIFIVE_DIR/singbox.py"
ln -sf "$RESIFIVE_DIR/rf.py" "$RF_BIN"
echo "  已装好,命令: rf"
}

# ------------------------------------------------------------------
# 收尾检查
# ------------------------------------------------------------------
step_check() {
echo "[5/5] 检查…"
for c in openvpn python3 rf; do
    if command -v "$c" >/dev/null 2>&1; then
        echo "  $c: OK ($(command -v "$c"))"
    else
        echo "  $c: 缺失!"; exit 1
    fi
done
if [ -x "${SOFTETHER_DIR}/vpnclient" ] || command -v vpnclient >/dev/null 2>&1; then
    echo "  vpnclient: OK"
else
    echo "  vpnclient: 缺失(全球库 SSL-VPN 用不了,OpenVPN 节点不受影响)"
fi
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
step_base_deps
step_softether
step_singbox
step_resifive
step_check

echo
echo "装完了,下一步:"
echo "  1) rf selftest          # 离线自测"
echo "  2) rf list --top 10     # 看 VPNGate 节点"
echo "  3) rf connect --yes     # 连上最快节点(会改默认路由,见 DESIGN.md)"
echo "  4) rf singbox --apply   # 生成五合一配置并重启 sing-box"
echo "  5) 客户端填五合一的节点就能用了,出口是 VPNGate 住宅 IP"
echo
echo "出口切换(核心功能):"
echo "  rf exit                 # 查看当前出口模式"
echo "  rf exit tunnel          # 住宅 IP 出口(走 VPNGate 隧道),注册、解锁用它"
echo "  rf exit direct          # VPS 直连出口,更快,日常用它"
echo "  切完重跑 rf singbox --apply 使生效"
echo
echo "CDN 优选(VMess-WS 专用,可选,平时不用):"
echo "  只有当 VPS IP 被墙、连不上、或者连接不稳定时才用得上。"
echo "  设法: rf cdn set <优选IP> [--domain <域名>],查看: rf cdn"
echo "  重要:优选改的是客户端连到 VPS 的入口,不是出口 IP;"
echo "  注册时服务方看到的仍是 VPNGate 住宅出口 IP,这一点不会变。"
