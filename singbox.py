#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
singbox.py - ResiFive 的 sing-box 五合一配置生成器 (v0.2.6)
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
    # 五合一协议入站端口(2026-12-11 用户经五合一脚本改端口后同步:
    # VLESS 19097 / VMess 2052 / Hy2 34207 / TUIC 47972 / AnyTLS 61191)
    "vless_reality": 19097,   # VLESS + Reality + Vision
    "vmess_ws": 2052,         # VMess + WebSocket(明文 WS,v0.2;TLS 见 v0.3)
    "hysteria2": 34207,       # Hysteria2(UDP,需 TLS 自签证书)
    "tuic": 47972,            # TUIC v5(UDP,需 TLS 自签证书)
    "anytls": 61191,          # AnyTLS(TCP,需 TLS 自签证书)
}

# Reality 握手目标:客户端先跟这个站握手,再由 sing-box 接管。
# 用常见大站,不要填不存在的域名。
# 注意:handshake.server 只能填主机名/IP,不能带端口(端口另有
# server_port 字段)。之前写成 "www.google.com:443" 带端口,
# sing-box 拿整个串当主机名去解析,自然 NXDOMAIN。
# 2026-12-11 再改:修掉带端口的写法后,握手仍报 "processed
# invalid connection",且 sing-box 自己当客户端也连不上。
# 根因是这台机上 Go 的解析器连 "www.google.com" 也解析不出
# (出站能连是因为客户端先解析好 IP 再发过来,服务端不用解析;
# Reality 握手是服务端自己拨号,必须自己解析)。
# 绕过办法:握手目标直接写 google.com 的 IP,不走 DNS;
# SNI 仍用 www.google.com(由 server_name 决定),IP 只用来拨号。
REALITY_DEST = "142.251.156.119"
REALITY_SERVER_NAMES = ["www.google.com"]

# Hy2/TUIC/AnyTLS 的 TLS 证书:优先用面板域名的 Let's Encrypt 证书
# (公开可信,客户端不用跳过校验就能连);没有/过期才退回自签证书。
# LE 证书 2027-03-10 到期,续期 cron 随 AimiliVPN 删掉了,到期前要接续期。
LE_CERT_DIR = "/var/lib/aimilivpn-acme/rn-vpn.xyg.kdns.fr_ecc"
LE_CERT_FILE = os.path.join(LE_CERT_DIR, "fullchain.cer")
LE_KEY_FILE = os.path.join(LE_CERT_DIR, "rn-vpn.xyg.kdns.fr.key")
LE_DOMAIN = "rn-vpn.xyg.kdns.fr"

# 凭证与证书默认放状态目录,不要放进仓库,也不要写进 README。
DEFAULT_STATE_DIR = os.path.expanduser("~/.local/share/resifive")
CREDS_FILE = "credentials.json"
CERT_FILE = "selfsigned.crt"
KEY_FILE = "selfsigned.key"


def state_dir():
    d = os.environ.get("RF_STATE_DIR") or DEFAULT_STATE_DIR
    os.makedirs(d, exist_ok=True)
    return d


def _apply_port_overrides():
    """端口覆盖:用户在五合一脚本里改了端口后,`rf ports sync` 会把新端口
    写到状态目录的 ports.json;这里读它并覆盖 PORTS,缺文件/坏文件时
    保持冻结默认值不动。generate_config() 每次调用都会先跑一次,
    保证同进程内改完立即生效。"""
    try:
        with open(os.path.join(state_dir(), "ports.json")) as f:
            ov = json.load(f)
    except (OSError, ValueError):
        return
    if not isinstance(ov, dict):
        return
    for k, v in ov.items():
        if k in PORTS and isinstance(v, int) and 1 <= v <= 65535:
            PORTS[k] = v
    # 五个入站端口必须互不相同,否则 sing-box 起不来;冲突时恢复默认
    ins = [PORTS[k] for k in ("vless_reality", "vmess_ws", "hysteria2",
                              "tuic", "anytls")]
    if len(set(ins)) != 5:
        PORTS.update({"vless_reality": 14443, "vmess_ws": 14444,
                      "hysteria2": 14445, "tuic": 14446, "anytls": 14447})


_apply_port_overrides()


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


def _detect_server_ip():
    """客户端连的服务器 IP(写进证书 SAN,供 Hy2/TUIC/AnyTLS 校验)。
    先读五合一脚本的 server_ip.log,读不到就返回 ''(只写 DNS SAN)。"""
    for p in ("/etc/s-box/server_ip.log", "/etc/s-box/server_ipcl.log"):
        try:
            with open(p) as f:
                ip = f.read().strip()
            if ip:
                return ip
        except OSError:
            continue
    return ""


def _tls_cert_paths():
    """Hy2/TUIC/AnyTLS 的证书:优先用 LE 证书(公开可信),其次自签。
    自签证书即使带 SAN 也过不了校验(不在任何信任库里),客户端
    必须跳过校验才能连;v2rayN 没把 allowInsecure 传给 AnyTLS,
    所以自签这条路在 AnyTLS/TUIC 上走不通。LE 证书是正解。
    返回 (crt, key),都没有返回 (None, None)。"""
    if os.path.exists(LE_CERT_FILE) and os.path.exists(LE_KEY_FILE):
        # openssl checkend:证书在 86400 秒(1 天)内不过期则返回 0
        r = subprocess.run(
            ["openssl", "x509", "-in", LE_CERT_FILE, "-noout",
             "-checkend", "86400"],
            capture_output=True, timeout=10)
        if r.returncode == 0:
            return LE_CERT_FILE, LE_KEY_FILE
    return ensure_selfsigned_cert()


def ensure_selfsigned_cert():
    """给 Hy2/TUIC/AnyTLS 用的自签证书。文件已存在就直接复用;
    没有就调系统 openssl 现场生成(没有 openssl 就返回 None,
    调用方在配置里留占位路径并打印警告,不伪造证书)。
    自签证书只做加密,不做身份校验,协议本身不依赖 CA。
    必须是叶子证书(非 CA)且带 SAN:旧证书是 CA:TRUE 且无 SAN,
    Go 的 x509 校验直接拒掉(AnyTLS/TUIC 报错
    "certificate is not standards compliant"),即使客户端设了
    allowInsecure 也一样——v2rayN 没把那个参数传给 AnyTLS。
    SAN 里写 DNS:resifive + 服务器 IP,客户端按 IP 连也能校验通过。"""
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
    san = "DNS:resifive"
    ip = _detect_server_ip()
    if ip:
        san += f",IP:{ip}"
    r = subprocess.run(
        [openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes",
         "-keyout", key, "-out", crt, "-days", "3650",
         "-subj", "/CN=resifive",
         "-addext", f"subjectAltName={san}",
         "-addext", "basicConstraints=CA:FALSE",
         "-addext", "keyUsage=digitalSignature,keyEncipherment",
         "-addext", "extendedKeyUsage=serverAuth"],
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
    _apply_port_overrides()  # 同进程内改完 ports.json 也能立即生效
    creds = load_or_create_credentials()
    crt, key = _tls_cert_paths()
    if crt is None:
        print("警告:没有可用的 TLS 证书;"
              "Hy2/TUIC/AnyTLS 的证书路径先留占位,装好证书后"
              "重跑 rf singbox 即可", file=sys.stderr)
        crt, key = "/path/to/selfsigned.crt", "/path/to/selfsigned.key"

    tls = {"enabled": True, "certificate_path": crt, "key_path": key}

    inbounds = [
        {  # 1. VLESS + TLS:标准 TLS,用面板域名的 LE 证书。
            # 曾用 Reality,但 Xray 客户端连不上(sing-box 客户端
            # 能通,实测 HTTP 302;Xray 一律 "processed invalid
            # connection")。Reality 握手目标用 IP 绕 DNS 后 sing-box
            # 通了,Xray 仍不通,疑似 Xray 与 sing-box 1.14.8 的
            # Reality 实现不兼容。改回标准 TLS,各客户端都稳。
            # (2026-12-11 v0.2.9;Reality 配置保留在 REALITY_* 常量
            # 与 credentials.json 里,需要时可再切回去。)
            "type": "vless", "tag": "vless-tls",
            "listen": "0.0.0.0", "listen_port": PORTS["vless_reality"],
            "users": [{"uuid": creds["vless_uuid"], "flow": "xtls-rprx-vision"}],
            "tls": dict(tls, server_name="rn-vpn.xyg.kdns.fr"),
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
            # TUIC 走 QUIC,必须显式声明 ALPN h3,缺了它客户端
            # 的 QUIC 握手谈不拢、一个连接都到不了服务端。
            # (2026-12-11 对比 3T:3T 的 TUIC 有 alpn h3,能通;
            # rn-sjc 的没有,一个包都没到过。Hy2 不用显式写也能通。)
            "tls": dict(tls, alpn=["h3"]),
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
