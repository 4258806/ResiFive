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
# 用法(在目标机上,需 root):
#   bash install.sh            # 交互安装(二进制模式;sing-box-yg 菜单选 1,之后四个提示都回车用默认)
#   bash install.sh --yes      # 不交互:sing-box-yg 自动选 1 安装、全部默认(最新内核/自签证书/随机端口)
#   bash install.sh --dry-run  # 只打印每一步会做什么,不执行(M26)
#   bash install.sh --tarball resifive-<版本>-linux-amd64.tar.gz
#                              # 用本地二进制包安装(仍验同目录 .sha256)
#   bash install.sh --source   # 开发模式:从同目录源码 rf.py/singbox.py
#                              # 安装(公开仓库没有源码,仅私有源码仓可用)
# 环境变量:RESIFIVE_VERSION 指定版本,RESIFIVE_RELEASE_BASE 指定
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
RESIFIVE_VERSION="${RESIFIVE_VERSION:-0.3.0}"
RESIFIVE_RELEASE_BASE="${RESIFIVE_RELEASE_BASE:-https://github.com/4258806/ResiFive/releases/download}"
INSTALL_MODE="${RESIFIVE_INSTALL_MODE:-binary}"
LOCAL_TARBALL=""

YES=0
ONLY=""
DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --yes) YES=1 ;;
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

# M26:干跑只打印计划,不执行任何安装;每行都标 [dry-run] 未执行,
# 绝不能让人以为已经装了。
if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] 未执行:以下步骤都只打印,不安装任何东西"
    if [ -n "$ONLY" ]; then
        echo "[dry-run] 未执行: 只装组件 $ONLY"
    else
        echo "[dry-run] 未执行: [1/5] 安装基础依赖(openvpn/curl/jq/python3/openssl)"
        echo "[dry-run] 未执行: [2/5] 安装 SoftEther VPN 客户端(先备份旧配置,下载后验 SHA-256 再编译)"
        echo "[dry-run] 未执行: [3/5] 安装 sing-box(勇哥五合一,固定 commit ${SB_YG_COMMIT},下载后验 SHA-256 再执行)"
        if [ "$INSTALL_MODE" = "source" ]; then
            echo "[dry-run] 未执行: [4/5] 安装 ResiFive(开发模式:同目录源码,先备份 ${RESIFIVE_DIR})"
        elif [ -n "$LOCAL_TARBALL" ]; then
            echo "[dry-run] 未执行: [4/5] 安装 ResiFive 二进制(本地包 ${LOCAL_TARBALL},先验 SHA256,先备份 ${RESIFIVE_DIR})"
        else
            echo "[dry-run] 未执行: [4/5] 安装 ResiFive 二进制(下载 Release v${RESIFIVE_VERSION} 并验 SHA256,先备份 ${RESIFIVE_DIR})"
        fi
        echo "[dry-run] 未执行: [5/5] 检查(openvpn/python3/rf/vpnclient)"
    fi
    exit 0
fi

# ------------------------------------------------------------------
# 基础依赖(两个系统一样,都用 apt)
# ------------------------------------------------------------------
step_base_deps() {
echo "[1/5] 安装基础依赖(openvpn/curl/jq/python3/openssl)…"
# L15:apt-get update 失败不再用 || true 掩盖(set -e 下直接报错退出,
# 否则后续 apt-get install 会在陈旧/损坏的源上装,错因更难查)。
apt-get update -qq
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
        # L15:build-essential 是编译必需,装不上不再 || true 掩盖,
        # 否则 make 失败时错因难查;set -e 下直接报错退出。
        apt-get install -y build-essential
        TMPD="$(mktemp -d)"
        trap 'rm -rf "$TMPD"' EXIT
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
        trap - EXIT
        rm -rf "$TMPD"
        echo "  SoftEther 客户端已装好并启动"
    fi
fi
}

# ------------------------------------------------------------------
# sing-box:调勇哥的 sing-box-yg 安装器(固定 commit,先验 SHA-256 再执行)
# ------------------------------------------------------------------
step_singbox() {
echo "[3/5] 安装 sing-box(勇哥五合一)…"
if command -v sb >/dev/null 2>&1; then
    echo "  sb 已装,跳过安装;想更新在菜单里选 7(脚本)/8(内核)"
else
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
    trap 'rm -f "$_sb_file"' EXIT
    fetch_verified "$SB_YG_INSTALLER" "$SB_YG_SHA256" \
        "${_sb_dir}/sb.sh" "$_sb_file"
    if [ "$YES" = 1 ]; then
        # 教训:sing-box-yg 安装器先出主菜单,不是直接装。只给回车会在菜单
        # 上空输入直接退出。--yes 时按顺序喂:1 安装、回车(开端口)、回车
        # (最新内核)、回车(自签证书)、回车(随机端口)、0 退出,多给两个
        # 回车防备中间有额外提示。
        echo "  --yes 模式:自动选 1 安装,全部默认(最新内核/自签证书/随机端口),装完退出"
        printf '1\n\n\n\n\n0\n\n\n' | bash "$_sb_file"
    else
        echo "  交互式:菜单选 1 安装,之后四个提示都直接回车用默认即可"
        bash "$_sb_file"
    fi
    rm -f "$_sb_file"
    trap - EXIT
fi
}

# ------------------------------------------------------------------
# ResiFive 本体:默认二进制模式(下载 Release 包 + SHA256 校验),
# --source 开发模式才从同目录源码装。装到 /opt/resifive,
# rf / resifive-panel 命令链到 /usr/local/bin。
# ------------------------------------------------------------------
backup_old_resifive() {
    # M25:覆盖安装前备份旧版,带时间戳,可回滚。备份放在 /opt 下,
    # 卸载时一并清,平时须手工删旧备份。
    if [ -d "$RESIFIVE_DIR" ] && [ -n "$(ls -A "$RESIFIVE_DIR" 2>/dev/null)" ]; then
        _rf_bak="${RESIFIVE_DIR}.bak-$(date +%Y%m%d-%H%M%S)"
        cp -a "$RESIFIVE_DIR" "$_rf_bak" \
            && echo "  已备份旧版 ResiFive: $_rf_bak (回滚: rm -rf $RESIFIVE_DIR && mv $_rf_bak $RESIFIVE_DIR)"
    fi
}

step_resifive_source() {
    echo "[4/5] 安装 ResiFive(开发模式:源码)…"
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ ! -f "$SCRIPT_DIR/rf.py" ] || [ ! -f "$SCRIPT_DIR/singbox.py" ]; then
        echo "开发模式需要同目录有 rf.py / singbox.py(公开仓库不含源码)" >&2
        echo "正式安装请去掉 --source,走二进制模式" >&2
        exit 1
    fi
    backup_old_resifive
    mkdir -p "$RESIFIVE_DIR"
    # 教训:如果脚本就在 /opt/resifive 里跑(先拷过去再装),源和目标是同一
    # 个文件,cp 会报错退出。先判是不是同一目录,是就跳过 cp。
    if [ "$SCRIPT_DIR" != "$RESIFIVE_DIR" ]; then
        cp "$SCRIPT_DIR/rf.py" "$SCRIPT_DIR/singbox.py" "$RESIFIVE_DIR/"
        # 面板源码一并装(开发模式面板仍走 panel.py)
        if [ -d "$SCRIPT_DIR/panel" ]; then
            mkdir -p "$RESIFIVE_DIR/panel"
            cp "$SCRIPT_DIR/panel/panel.py" \
               "$SCRIPT_DIR/panel/setup_auth.py" \
               "$SCRIPT_DIR/panel/install-panel.sh" \
               "$RESIFIVE_DIR/panel/" 2>/dev/null || true
            [ -f "$SCRIPT_DIR/panel/cert-renew.sh" ] && \
                cp "$SCRIPT_DIR/panel/cert-renew.sh" "$RESIFIVE_DIR/panel/"
            rm -rf "$RESIFIVE_DIR/panel/static"
            cp -a "$SCRIPT_DIR/panel/static" "$RESIFIVE_DIR/panel/static"
        fi
        cp "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/uninstall.sh" \
           "$RESIFIVE_DIR/" 2>/dev/null || true
    fi
    chmod +x "$RESIFIVE_DIR/rf.py" "$RESIFIVE_DIR/singbox.py"
    ln -sf "$RESIFIVE_DIR/rf.py" "$RF_BIN"
    printf 'source\n' > "$RESIFIVE_DIR/.install-mode"
    echo "  已装好(开发模式),命令: rf"
}

step_resifive_binary() {
    echo "[4/5] 安装 ResiFive 二进制(v${RESIFIVE_VERSION})…"
    case "$(uname -m)" in
        x86_64|amd64) _arch="amd64" ;;
        aarch64|arm64) _arch="arm64" ;;
        *) echo "不支持的架构: $(uname -m)(Release 只发 amd64/arm64)" >&2
           exit 1 ;;
    esac
    _pkg="resifive-${RESIFIVE_VERSION}-linux-${_arch}.tar.gz"
    _tmpd="$(mktemp -d)"
    trap 'rm -rf "$_tmpd"' EXIT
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
    # 符号/硬链接条目可指到包外,cp -a 跟随即写出安装目录,一律拒绝
    if tar -tvzf "$_tmpd/$_pkg" | grep -Eq '^[lh]'; then
        echo "包内含链接条目,拒绝安装" >&2; exit 1
    fi
    mkdir -p "$_tmpd/stage"
    tar -xzf "$_tmpd/$_pkg" -C "$_tmpd/stage" --no-same-owner
    for _need in lib/rf/rf lib/panel/resifive-panel \
                 panel/static/index.html panel/install-panel.sh; do
        if [ ! -e "$_tmpd/stage/$_need" ]; then
            echo "包不完整,缺 $_need,拒绝安装" >&2; exit 1
        fi
    done
    if find "$_tmpd/stage" -name '*.py' -print | grep -q .; then
        echo "包内含 .py 源码,与闭源发布不符,拒绝安装" >&2; exit 1
    fi
    backup_old_resifive
    mkdir -p "$RESIFIVE_DIR"
    cp -a "$_tmpd/stage/." "$RESIFIVE_DIR/"
    chmod +x "$RESIFIVE_DIR/lib/rf/rf" \
             "$RESIFIVE_DIR/lib/panel/resifive-panel"
    ln -sf "$RESIFIVE_DIR/lib/rf/rf" "$RF_BIN"
    ln -sf "$RESIFIVE_DIR/lib/panel/resifive-panel" "$PANEL_BIN"
    printf 'binary\n' > "$RESIFIVE_DIR/.install-mode"
    rm -rf "$_tmpd"
    trap - EXIT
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
echo "[5/5] 检查…"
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
