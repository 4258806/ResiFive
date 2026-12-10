#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
singbox.py - ResiFive 的 sing-box 五合一配置生成器 (v0.2)
只依赖 Python 3 标准库(+生成自签证书时用系统 openssl)。

端口常量(冻结):下面的端口一经定稿,以后版本永不改动。
AimiliVPN 曾经把代理从 8500 改成 1081,结果把九合一走 VPNGate 的
线弄断了——ResiFive 绝不重蹈覆辙。改端口宁可大版本号升级+明确通告,
也不悄悄换。

出口模式:generate_config(exit_mode) 决定路由的 final 出站。
  tunnel = 出口走 VPNGate 隧道,是住宅 IP,注册、解锁用它;
  direct = 出口直连 VPS,更快,日常用它。
模式存在 rf.py 的 config.json 里,由 `rf exit` 切换,这里只负责
按模式生成配置,不自己存模式。

CDN 优选:不改这里的任何入站。优选改的是客户端连到 VPS 的入口
(客户端改连优选 IP,Host/SNI 还是域名),不是出口 IP;
注册时服务方看到的仍是 VPNGate 住宅出口 IP。优选地址只存在
rf.py 的 config.json 里,由 `rf cdn` 管理,生成配置时原样
打印出来提醒用户,不塞进 sing-box JSON。
"""

import argparse
import base64
import json
import os
import secrets
import subprocess
import sys
import uuid

# ------------------------------------------------------------------
# 冻结端口常量:唯一定义处。rf.py 从这里 import,不要在别处硬编码。
# ------------------------------------------------------------------
PORTS = {
    # 隧道 SOCKS5 代理(rf connect 起的那个),五合一 outbound 的出口。
    # 只监听 127.0.0.1,不对外暴露。
    "tunnel_socks": 11801,
    # 五合一协议入站端口
    "vless_reality": 14443,   # VLESS + Reality + Vision
    "vmess_ws": 14444,        # VMess + WebSocket(明文 WS,v0.2;TLS 见 v0.3)
    "hysteria2": 14445,       # Hysteria2(UDP,需 TLS 自签证书)
    "tuic": 14446,            # TUIC v5(UDP,需 TLS 自签证书)
    "anytls": 14447,          # AnyTLS(TCP,需 TLS 自签证书)
}

# Reality 握手目标:客户端先跟这个站握手,再由 sing-box 接管。
# 用常见大站,不要填不存在的域名。
REALITY_DEST = "www.microsoft.com:443"
REALITY_SERVER_NAMES = ["www.microsoft.com"]

# 凭证与证书默认放状态目录,不要放进仓库,也不要写进 README。
DEFAULT_STATE_DIR = os.path.expanduser("~/.local/share/resifive")
CREDS_FILE = "credentials.json"
CERT_FILE = "selfsigned.crt"
KEY_FILE = "selfsigned.key"


def state_dir():
    d = os.environ.get("RF_STATE_DIR") or DEFAULT_STATE_DIR
    os.makedirs(d, exist_ok=True)
    return d


def _b64url(nbytes):
    """n 字节随机数 -> base64url(无填充),供 Reality 私钥用。"""
    return base64.urlsafe_b64encode(secrets.token_bytes(nbytes)).decode(
        "ascii").rstrip("=")


def load_or_create_credentials():
    """凭证:UUID/密码第一次生成后存起来(600 权限),以后复用,
    免得每次重新生成配置就把客户端的节点全弄失效。
    Reality 私钥同样复用;公钥要由 sing-box 推导,见 README。"""
    path = os.path.join(state_dir(), CREDS_FILE)
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    creds = {
        "vless_uuid": str(uuid.uuid4()),
        "vmess_uuid": str(uuid.uuid4()),
        "hysteria2_password": secrets.token_urlsafe(16),
        "tuic_uuid": str(uuid.uuid4()),
        "tuic_password": secrets.token_urlsafe(16),
        "anytls_password": secrets.token_urlsafe(16),
        "reality_private_key": _b64url(32),
        "reality_short_id": secrets.token_hex(4),
    }
    with open(path, "w") as f:
        json.dump(creds, f, indent=2)
    os.chmod(path, 0o600)
    return creds


def ensure_selfsigned_cert():
    """给 Hy2/TUIC/AnyTLS 用的自签证书。文件已存在就直接复用;
    没有就调系统 openssl 现场生成(没有 openssl 就返回 None,
    调用方在配置里留占位路径并打印警告,不伪造证书)。
    自签证书只做加密,不做身份校验,协议本身不依赖 CA。"""
    sd = state_dir()
    crt = os.path.join(sd, CERT_FILE)
    key = os.path.join(sd, KEY_FILE)
    if os.path.exists(crt) and os.path.exists(key):
        return crt, key
    openssl = None
    for d in os.environ.get("PATH", "").split(os.pathsep):
        p = os.path.join(d, "openssl")
        if os.path.isfile(p) and os.access(p, os.X_OK):
            openssl = p
            break
    if not openssl:
        return None, None
    r = subprocess.run(
        [openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes",
         "-keyout", key, "-out", crt, "-days", "3650",
         "-subj", "/CN=resifive"],
        capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        return None, None
    os.chmod(key, 0o600)
    return crt, key


def generate_config(exit_mode="tunnel"):
    """生成 sing-box 配置 dict(五合一入站 + 隧道出站)。
    exit_mode 决定路由的 final 出站:
      tunnel = 默认走隧道,出口是 VPNGate 住宅 IP(注册、解锁用);
      direct = 默认直连 VPS,更快(日常用)。
    两种模式下 tunnel/direct 两个出站都保留,切换只是改 final,
    不用重建配置。
    路由规则:默认走 final;局域网/面板/本地服务直连,
    跟 AimiliVPN 的「管理面板、本地服务、局域网地址不走代理」一个意思。
    VMess WS 在 v0.2 是明文 WS(不要在公网裸奔,上线前走 v0.3 的 TLS);
    Hy2/TUIC/AnyTLS 用自签证书加密。"""
    if exit_mode not in ("tunnel", "direct"):
        raise ValueError(f"出口模式只认 tunnel/direct,不是 {exit_mode!r}")
    creds = load_or_create_credentials()
    crt, key = ensure_selfsigned_cert()
    if crt is None:
        print("警告:本机没有 openssl,自签证书没生成;"
              "Hy2/TUIC/AnyTLS 的证书路径先留占位,装好 openssl 后"
              "重跑 rf singbox 即可", file=sys.stderr)
        crt, key = "/path/to/selfsigned.crt", "/path/to/selfsigned.key"

    tls = {"enabled": True, "certificate_path": crt, "key_path": key}

    inbounds = [
        {  # 1. VLESS + Reality + Vision:最常用,不用域名不用证书
            "type": "vless", "tag": "vless-reality",
            "listen": "0.0.0.0", "listen_port": PORTS["vless_reality"],
            "users": [{"uuid": creds["vless_uuid"], "flow": "xtls-rprx-vision"}],
            "tls": {
                "enabled": True, "server_name": REALITY_SERVER_NAMES[0],
                "reality": {
                    "enabled": True,
                    "handshake": {"server": REALITY_DEST,
                                  "server_port": 443},
                    "private_key": creds["reality_private_key"],
                    "short_id": [creds["reality_short_id"]],
                },
            },
        },
        {  # 2. VMess + WebSocket:v0.2 明文 WS,TLS 走 v0.3(接 acme 证书)
            "type": "vmess", "tag": "vmess-ws",
            "listen": "0.0.0.0", "listen_port": PORTS["vmess_ws"],
            "users": [{"uuid": creds["vmess_uuid"]}],
            "transport": {"type": "ws", "path": "/resifive"},
        },
        {  # 3. Hysteria2(UDP,自签证书)
            "type": "hysteria2", "tag": "hysteria2",
            "listen": "0.0.0.0", "listen_port": PORTS["hysteria2"],
            "users": [{"password": creds["hysteria2_password"]}],
            "tls": dict(tls),
        },
        {  # 4. TUIC v5(UDP,自签证书)
            "type": "tuic", "tag": "tuic",
            "listen": "0.0.0.0", "listen_port": PORTS["tuic"],
            "users": [{"uuid": creds["tuic_uuid"],
                       "password": creds["tuic_password"]}],
            "congestion_control": "bbr",
            "tls": dict(tls),
        },
        {  # 5. AnyTLS(TCP,自签证书)
            "type": "anytls", "tag": "anytls",
            "listen": "0.0.0.0", "listen_port": PORTS["anytls"],
            "users": [{"password": creds["anytls_password"]}],
            "tls": dict(tls),
        },
    ]

    outbounds = [
        {  # 所有协议的出口:走隧道 SOCKS5 代理,出口是 VPNGate 节点
            "type": "socks", "tag": "tunnel",
            "server": "127.0.0.1", "server_port": PORTS["tunnel_socks"],
            "version": "5",
        },
        {"type": "direct", "tag": "direct"},   # 局域网/本地服务直连
        {"type": "block", "tag": "block"},     # 广告/隐私域名可接这里
    ]

    route = {
        "rules": [
            # 私有地址与局域网直连,不走隧道
            {"ip_cidr": ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
                         "127.0.0.0/8"], "outbound": "direct"},
        ],
        # 出口模式: tunnel 走 VPNGate 住宅 IP,direct 直连 VPS
        "final": exit_mode,
    }

    return {
        "log": {"level": "info"},
        "inbounds": inbounds,
        "outbounds": outbounds,
        "route": route,
    }


def write_config(cfg, path):
    """写配置 JSON。只写文件,不重启服务(重启是 rf singbox --apply 的事)。"""
    with open(path, "w") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
    print(f"配置已写入 {path}")


def main():
    ap = argparse.ArgumentParser(description="生成 ResiFive sing-box 五合一配置")
    ap.add_argument("--out", default=None,
                    help="输出路径(默认 ~/.local/share/resifive/sing-box.json)")
    ap.add_argument("--show", action="store_true", help="只打印,不写文件")
    ap.add_argument("--exit-mode", default="tunnel", choices=["tunnel", "direct"],
                    help="出口模式:tunnel 走 VPNGate 住宅 IP,direct 直连 VPS")
    args = ap.parse_args()
    cfg = generate_config(exit_mode=args.exit_mode)
    if args.show:
        print(json.dumps(cfg, indent=2, ensure_ascii=False))
        return 0
    out = args.out or os.path.join(state_dir(), "sing-box.json")
    write_config(cfg, out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
