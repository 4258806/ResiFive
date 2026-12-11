#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
rf.py - ResiFive 命令行工具 (v0.2.9)
ResiFive = VPNGate 免费住宅 IP 节点管理 + sing-box 五合一协议
(VLESS Reality / VMess WS / Hysteria2 / TUIC / AnyTLS)。

用法:
  rf list [--country JP,KR,US] [--top 10] [--min-speed 50000000] [--saved]
  rf test [--country JP] [--top 5]              # 本机 ping + 端口探测
  rf pick [--country JP] [--out node.ovpn] [--residential|--any]
  rf connect [--country JP] [--yes] [--residential|--any]
  rf status                                     # 当前隧道与节点
  rf disconnect                                 # 断开隧道
  rf singbox [--out config.json] [--apply]      # 生成 sing-box 五合一配置
  rf exit [tunnel|direct]                       # 查看/切换出口模式
  rf cdn [show|set <IP>|clear]                 # 设置 CDN 优选地址
                                                # (VMess-WS 专用,可选)
  rf fav <IP>                                   # 收藏一个已测过的节点
  rf unfav <IP>                                 # 取消收藏
  rf favs                                       # 列出已积累的节点(收藏优先)
  rf ports sync                                 # 同步五合一脚本改好的端口
  rf subfix                                     # 只重写订阅链接
  rf selftest                                   # 离线自测(不联网)

v0.2.9 新增:
  VLESS 改 Reality 为标准 TLS(LE 证书):Reality 与 Xray
  不兼容——sing-box 客户端能通(HTTP 302),Xray 一律
  "processed invalid connection"。改回 TLS 后实测
  sing-box 客户端经 VLESS+TLS 访 google 通(HTTP 302)。
  TUIC 的 ALPN 修复(v0.2.8)已确认:用户 21:00 实测
  TUIC 210ms 通。

v0.2.8 新增:
  修 TUIC 不通:TUIC 的 TLS 里缺 ALPN,客户端 QUIC 握手
  谈不拢、一个包都到不了服务端。对比 3T(能通)的配置发现
  3T 的 TUIC 有 alpn ["h3"],rn-sjc 的没有。补上 alpn h3。
  (Hy2 不用显式写也能通,只有 TUIC 要。)

v0.2.7 新增:
  VLESS Reality 真通了:握手目标改成 google.com 的 IP
  (142.251.156.119),不走 DNS;SNI 仍是 www.google.com。
  根因:这台机上 Go 的解析器连正确域名也解析不出,
  Reality 握手是服务端自己拨号,必须自己解析,所以一直失败;
  出站能连是因为客户端先解析好 IP 再发过来。
  实测 sing-box 当客户端经 Reality 访 google 通(HTTP 302)。

v0.2.6 新增:
  修 VLESS Reality 仍不通的真凶:handshake.server 里写了
  "www.google.com:443"(带端口),sing-box 拿整个串当主机名去
  解析,自然 NXDOMAIN。之前误判成 Go 解析器坏了 / 微软域名
  问题,其实是配置写法错了。server 只填主机名
  (www.google.com),端口另有 server_port 字段。

v0.2.5 新增:
  订阅 URL 永不被五合一脚本污染:订阅地址实际 serving 的是
  /root/websbox/<uuid>/jhsub.txt,它是个指向 /etc/s-box/jhsub.txt
  的软链;五合一脚本每次运行都会把那个文件写坏(空地址/null)。
  改成软链指到 ResiFive 自己的 subscription.txt(脚本碰不到),
  `rf subfix`/`rf ports sync`/`rf singbox --apply` 都会同步写
  两份。实测:往 /etc/s-box/jhsub.txt 写坏链接后 URL 仍出 5 条正确链接。

v0.2.4 新增:
  修 3 个节点仍不通(v0.2.3 之后用户重测还是 2 个):
  (1)VLESS Reality 的 DNS:www.microsoft.com 在 sing-box 的 Go
  解析器里持续报 NXDOMAIN(系统 dig 正常,google.com 能解析能连),
  握手目标改成 www.google.com。
  (2)自签证书走不通:即使带 SAN、改成叶子证书,自签也不在任何
  信任库里,客户端必须跳过校验才能连;v2rayN 没把 allowInsecure
  传给 AnyTLS。Hy2/TUIC/AnyTLS 改用面板域名的 Let's Encrypt
  证书(公开可信,客户端正常校验就能连),SNI 用 rn-vpn.xyg.kdns.fr。
  LE 证书 2027-03-10 到期,续期 cron 已删,到期前要接续期;过期
  或缺失时自动退回自签证书。

v0.2.3 新增:
  修 3 个节点不通(2026-12-11 晚实测只通 VMess/Hy2):
  (1)VLESS Reality 公钥错配:public.key 文件是另一次
  `sing-box generate reality-keypair` 的产物,跟 credentials.json
  里的私钥对不上。订阅链接的 pbk 改成从私钥现推(纯 Python
  X25519,RFC 7748),不再读 public.key 文件。
  (2)自签证书无 SAN 且是 CA:TRUE,Go 的 x509 直接拒掉
  (AnyTLS/TUIC 报错 "certificate is not standards compliant")。
  证书改成叶子证书(CA:FALSE),SAN 带 DNS:resifive + 服务器 IP。
  旧证书已备份,删掉后由 `rf singbox --apply` 重建。
  另:Reality 握手目标 www.microsoft.com 在 sing-box 里曾报
  NXDOMAIN(系统 dig 正常),待用户重测确认是否仍有问题。

v0.2.2 新增:
  端口自由更换:五合一脚本改端口只写它自己的 sb10/sb11.json,跑着的
  sing-box 用 ResiFive 的 sb.json,两边不同步,改了等于没改,订阅
  链接还会被脚本的生成器写坏。新增 `rf ports sync`:从 sb11/sb10.json
  读新端口,写进 ports.json 覆盖,重载配置、重启 sing-box 并按 live
  配置重写订阅链接。`rf subfix` 只重写链接。`rf singbox --apply`
  后也会自动重写链接。端口覆盖文件在状态目录 ports.json,缺文件
  时用冻结默认值,五口冲突时自动恢复默认。

v0.2.1 新增:
  策略路由隔离管理流量(修 2026-12-11 面板连隧道后 SSH/面板全断):
  openvpn 加 --route-nopull --route-noexec,完全不碰路由表,主默认
  路由全程不动;openvpn 起后、tun0 出现后再建策略路由(table 100,
  fwmark 0x1),隧道 SOCKS5 代理改用 nobody 身份跑,只有它的出站
  流量走 tun0,其余一切(SSH、面板、Komari agent、openvpn 本身)
  走主路由。disconnect 无论状态文件在不在都清掉策略路由残留。
  旧的 keep_ssh_route(只保 SSH_CLIENT 一个 IP,面板触发时为空)
  已删掉,不留"已保护"的假印象。

v0.2 新增:
  按 ISP 挑节点:VPNGate CSV 里没有 ISP 字段,改走 ip-api.com 免费
  接口批量查(无密钥,结果缓存 7 天)。能认出 SoftEther/云厂商/
  机房 ASN(非住宅),pick 默认只挑住宅 ISP 的节点,再按实测延迟排;
  --any 允许任何 ISP。分类是启发式规则,见 classify_isp() 的注释,
  误判时用 --any 绕过,或在代码里补规则。
  IP 积累:每次 list/test/pick/connect 都把节点记进 nodes.json
  (IP、国家、ISP、最后见到、最后实测延迟、成功/失败、收藏标记),
  好 IP 靠长期测试沉淀下来,不是一次拉完。rf list 会把已存的
  节点标出来,rf favs 看积累成果。

出口模式(核心功能,见 DESIGN.md):
  tunnel = 出口走 VPNGate 隧道,是住宅 IP,注册、解锁用它(默认);
  direct = 出口直连 VPS,更快,日常用它。
  `rf exit` 查看当前模式,`rf exit direct` 切换,切换后重跑
  `rf singbox --apply` 使生效。

CDN 优选(VMess-WS 专用,可选):
  只有当 VPS IP 被墙、连不上、或者连接不稳定时才用得上,平时不用。
  优选改的是客户端连到 VPS 的入口,不是出口 IP;注册时服务方看到的
  仍是 VPNGate 住宅出口 IP,这一点不会变。
  `rf cdn set <优选IP> [--domain <域名>]` 设置,`rf cdn` 查看。

原理:
  VPNGate 公开接口 https://www.vpngate.net/api/iphone/ 返回 CSV,
  每行最后一个字段是该节点的完整 OpenVPN 配置(base64),自带 CA 证书,
  无需账号,解码出来就是能直接用的 .ovpn 文件。
  CSV 里的 Ping/Speed 是 VPNGate 日本侧测的,到你机器的真实延迟
  一定要用 test 从本机测,别只看 CSV 数字。

  两层结构(见 DESIGN.md):
    下层:VPNGate 隧道管理(rf connect/status/disconnect)——拉节点、
          测速、连 OpenVPN 隧道、起一个 SOCKS5 代理(出口走隧道)。
    上层:sing-box 五合一(rf singbox)——5 个协议 inbound,
          outbound 统一走 SOCKS5 到下层的隧道代理。

  注意:节点是志愿者共享的,随时上下线,必须自动重选,不能写死一个。
  住宅 IP 随时会变,列表只是快照,要定时重拉重测。

依赖: 仅 Python 3 标准库;test 需要系统 ping;connect 需要 openvpn
      与 root 权限;sing-box 配置生成需要 openssl(仅用于自签证书,
      没有也能生成配置,但 Hy2/TUIC/AnyTLS 的 TLS 证书要另外补)。

SoftEther/SSL-VPN: v0.2 只支持 OpenVPN。全球库里的 SSL-VPN 节点
需要 SoftEther 客户端,那是 v0.3 的事(见 DESIGN.md),这里不假装支持。
"""

import argparse
import base64
import json
import os
import secrets
import signal
import socket
import subprocess
import sys
import time
import urllib.request
import uuid

# sing-box 相关端口与隧道代理端口集中定义在 singbox.py,
# 这里只 import,保证"端口常量只在一处",版本之间永不改动。
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    from singbox import PORTS
except ImportError:  # 单文件拷贝使用时,退回内置默认值(与 singbox.py 保持一致)
    PORTS = {
        "tunnel_socks": 11801,
        "vless_reality": 14443,
        "vmess_ws": 14444,
        "hysteria2": 14445,
        "tuic": 14446,
        "anytls": 14447,
    }

API_URL = "https://www.vpngate.net/api/iphone/"
HEADER = ["HostName", "IP", "Score", "Ping", "Speed", "CountryLong",
          "CountryShort", "NumVpnSessions", "Uptime", "TotalUsers",
          "TotalTraffic", "LogType", "Operator", "Message",
          "OpenVPN_ConfigData_Base64"]

# 默认状态目录,可被环境变量 RF_STATE_DIR 覆盖(测试用)。
DEFAULT_STATE_DIR = os.path.expanduser("~/.local/share/resifive")
STATE_FILE = "state.json"
OVPN_FILE = "node.ovpn"
PROXY_LOG = "socks-proxy.log"
OPENVPN_LOG = "openvpn.log"

# 内置样例:前 14 个字段照抄 2026-12-10 实测的 VPNGate 返回,
# 配置字段用最小合法 ovpn 文本编码,仅用于离线验证解析逻辑。
SAMPLE_OVPN = (
    "client\ndev tun\nproto tcp\nremote 219.100.37.211 443\n"
    "resolv-retry infinite\nnobind\npersist-key\npersist-tun\nverb 3\n"
)
SAMPLE_CSV = (
    "*vpn_servers\n\n"
    "#HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,"
    "NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,"
    "Message,OpenVPN_ConfigData_Base64\n\n"
    "public-vpn-197,219.100.37.211,2809072,26,318972083,Japan,JP,94,"
    "4085896001,16470899,822572830592434,2weeks,"
    "Daiyuu Nobori_ Japan. Academic Use Only.,,"
    + base64.b64encode(SAMPLE_OVPN.encode()).decode() + "\n\n"
    "public-vpn-94,219.100.37.56,2683939,16,204119929,Japan,JP,92,"
    "4085880390,17008769,1187761798377863,2weeks,"
    "Daiyuu Nobori_ Japan. Academic Use Only.,,"
    + base64.b64encode(SAMPLE_OVPN.encode()).decode() + "\n"
)


def state_dir():
    """状态目录:环境变量优先,其次默认 ~/.local/share/resifive。"""
    d = os.environ.get("RF_STATE_DIR") or DEFAULT_STATE_DIR
    os.makedirs(d, exist_ok=True)
    return d


def api_url(cli_value=None):
    """API 地址:命令行 --api-url 优先,其次环境变量 RF_API_URL(测试用),
    最后默认 VPNGate 官方接口。"""
    return cli_value or os.environ.get("RF_API_URL") or API_URL


# ------------------------------------------------------------------
# VPNGate CSV 解析与拉取(源自原型 vg.py,保持解析逻辑不变)
# ------------------------------------------------------------------

def parse_csv(text):
    """解析 VPNGate CSV。先从右剥掉 base64 配置字段(不含逗号),
    再按前 14 个字段切分,Message 里即使有逗号也不会错位。
    Message 字段经常是空的,会出现连续两个逗号,已按此处理。"""
    servers = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("*") or line.startswith("#"):
            continue
        head, sep, config_b64 = line.rpartition(",")
        if not sep or not config_b64:
            continue
        parts = head.split(",", 13)
        if len(parts) != 14:
            continue
        row = dict(zip(HEADER[:14], parts))
        row["OpenVPN_ConfigData_Base64"] = config_b64
        try:
            row["Score"] = int(row["Score"])
            row["Ping"] = int(row["Ping"])
            row["Speed"] = int(row["Speed"])
            row["NumVpnSessions"] = int(row["NumVpnSessions"])
        except ValueError:
            continue
        servers.append(row)
    return servers


def fetch_servers(url):
    """从 VPNGate 接口拉取节点列表。网络不通时抛出异常,由调用方
    转成一句人话(不要把 traceback 甩给用户)。"""
    req = urllib.request.Request(url, headers={"User-Agent": "resifive/0.1"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return parse_csv(resp.read().decode("utf-8", "replace"))


def rank(servers, countries=None, min_speed=0, max_ping=9999,
         max_sessions=9999):
    """按条件过滤,按 VPNGate 官方 Score 排序。
    Score 是官方综合评分(速度/稳定/在线时长),只做初筛;
    真正挑节点要用实测延迟,见 pick。"""
    out = []
    for s in servers:
        if countries and s["CountryShort"] not in countries:
            continue
        if s["Speed"] < min_speed or s["Ping"] > max_ping:
            continue
        if s["NumVpnSessions"] > max_sessions:
            continue
        out.append(s)
    out.sort(key=lambda s: s["Score"], reverse=True)
    return out


def speed_mbps(bps):
    return bps / 1_000_000


def show_table(servers, top=10, nodes=None):
    """节点列表:国家、IP、协议、Ping、速度、会话数、评分、主机名。
    协议列固定为 OpenVPN——iphone 接口只返回 OpenVPN 配置,
    SSL-VPN 节点在全球库里,要等 v0.3 的 SoftEther 支持。
    nodes 是积累库(传了就标出来):★=已收藏,·=已见过(在库里)。"""
    print(f"{'':<2} {'国家':<4} {'IP':<16} {'协议':<8} {'Ping':>5} {'速度':>8} "
          f"{'会话':>5} {'评分':>9}  主机名")
    for s in servers[:top]:
        mark = " "
        if nodes is not None and s["IP"] in nodes:
            mark = "★" if nodes[s["IP"]].get("favorite") else "·"
        print(f"{mark:<2} {s['CountryShort']:<4} {s['IP']:<16} {'OpenVPN':<8} "
              f"{s['Ping']:>5} {speed_mbps(s['Speed']):>7.0f}M "
              f"{s['NumVpnSessions']:>5} {s['Score']:>9}  {s['HostName']}")
    if nodes is not None:
        print("  (★=已收藏,·=已在积累库里;rf favs 看积累成果)")


def decode_ovpn(server):
    """把节点的 base64 配置解码成 ovpn 文本。"""
    return base64.b64decode(server["OpenVPN_ConfigData_Base64"]).decode(
        "utf-8", "replace")


def ovpn_remote(ovpn_text):
    """从 ovpn 文本里取 remote 行,返回 (host, port),取不到返回 (None, None)。
    VPNGate 配置里一般只有一行 remote。"""
    for line in ovpn_text.splitlines():
        line = line.strip()
        if line.startswith("remote "):
            parts = line.split()
            if len(parts) >= 3:
                try:
                    return parts[1], int(parts[2])
                except ValueError:
                    return parts[1], None
            if len(parts) == 2:
                return parts[1], None
    return None, None


def export_ovpn(server, path):
    """导出节点的 .ovpn 配置文件。VPNGate 配置有的带裸的
    auth-user-pass(要交互输账号),这里自动补一个凭证文件,
    账号密码都是 vpn(VPNGate 公开文档的默认值),免得连线时卡住。
    注意:VPNGate 的配置里这行常是注释掉的(#auth-user-pass),
    不处理它 openvpn 就不发账号,服务端会直接回 AUTH_FAILED
    (2026-12-11 实测:KDDI、NTT 两个节点都因此连不上)。"""
    raw = base64.b64decode(server["OpenVPN_ConfigData_Base64"])
    text = raw.decode("utf-8", "replace")
    lines = text.splitlines()
    fixed = []
    need_auth = False
    for line in lines:
        stripped = line.strip()
        if stripped in ("auth-user-pass", "#auth-user-pass"):
            need_auth = True
            fixed.append("auth-user-pass " + os.path.join(
                os.path.dirname(os.path.abspath(path)), "vpn-auth.txt"))
        else:
            fixed.append(line)
    if need_auth:
        with open(os.path.join(os.path.dirname(os.path.abspath(path)),
                               "vpn-auth.txt"), "w") as f:
            f.write("vpn\nvpn\n")
        os.chmod(os.path.join(os.path.dirname(os.path.abspath(path)),
                              "vpn-auth.txt"), 0o600)
        text = "\n".join(fixed) + "\n"
        raw = text.encode("utf-8")
    with open(path, "wb") as f:
        f.write(raw)
    host, port = ovpn_remote(text)
    print(f"已导出 {path} ({len(raw)} 字节),节点 {server['IP']} "
          f"({server['CountryLong']}),连接目标: {host}:{port}")


# ------------------------------------------------------------------
# 本机实测:ping + TCP 端口探测
# ------------------------------------------------------------------

def ping_once(ip, timeout=2):
    """ping 一次,返回 (丢包描述, 平均延迟)。ping 不通不抛异常,
    返回一句话,调用方照常显示。"""
    try:
        r = subprocess.run(["ping", "-c", "2", "-W", str(timeout), ip],
                           capture_output=True, text=True, timeout=timeout + 5)
        loss = "?"
        avg = ""
        for line in r.stdout.splitlines():
            if "packet loss" in line:
                loss = line.split(",")[2].strip()
            if "rtt min/avg" in line or "round-trip" in line:
                avg = line.split("=")[1].split("/")[1] + " ms"
        if "packet loss" not in r.stdout:
            return "ping 失败", ""
        return loss, avg
    except FileNotFoundError:
        return "本机没有 ping 命令", ""
    except Exception as e:
        return f"ping 出错: {e}", ""


def tcp_check(host, port, timeout=3):
    """TCP 端口探测:能连上返回 (True, 耗时毫秒),否则 (False, 原因)。
    只看端口通不通,不建隧道、不测速,跟 AimiliVPN 的检测一个意思。"""
    if not host or not port:
        return False, "配置里没有 remote 行"
    t0 = time.time()
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True, f"{(time.time() - t0) * 1000:.0f}ms"
    except Exception as e:
        return False, str(e)


def measure(server, timeout=3):
    """对一个节点做实测:ping 丢包/延迟 + TCP 端口/建连耗时。
    返回 dict,供 pick 排序用。
    延迟信号:优先用 ping 平均延迟;ping 不可用时(如沙箱禁 raw socket)
    改用 TCP 建连耗时——它同样是真实延迟,不拿 CSV 的数充数。
    可达性只看端口通不通,ping 失败不淘汰节点。"""
    loss, avg = ping_once(server["IP"], timeout=timeout)
    host, port = ovpn_remote(decode_ovpn(server))
    ok, detail = tcp_check(host, port, timeout=timeout)
    try:
        ping_ms = float(avg.replace(" ms", ""))
    except (ValueError, AttributeError):
        ping_ms = None
    try:
        tcp_ms = float(detail.replace("ms", ""))
    except (ValueError, AttributeError):
        tcp_ms = None
    if ping_ms is not None:
        latency_ms, latency_src = ping_ms, "ping"
    elif tcp_ms is not None:
        latency_ms, latency_src = tcp_ms, "tcp"
    else:
        latency_ms, latency_src = 99999.0, "-"
    return {
        "server": server, "loss": loss, "avg": avg, "avg_ms": ping_ms,
        "port_ok": ok, "port_detail": detail, "tcp_ms": tcp_ms,
        "latency_ms": latency_ms, "latency_src": latency_src,
        "reachable": ok,
    }


# ------------------------------------------------------------------
# ISP 查询与分类(v0.2):注册用的出口必须是住宅 ISP,不能是机房 IP。
# VPNGate CSV 里没有 ISP 字段,所以走 ip-api.com 免费接口批量查。
# 免费档无密钥,限速 45 次/分钟(单查)或 15 批/分钟(批量,每批 100 个);
# 这里只查实测过的候选节点(一般 5-10 个),一次批量请求就够,
# 结果缓存 7 天,避免每次都查。
# ------------------------------------------------------------------
ISP_CACHE_FILE = "isp-cache.json"
ISP_CACHE_TTL = 7 * 24 * 3600  # 缓存 7 天,ISP 归属不常变
ISP_API_URL = "http://ip-api.com/batch"


def isp_api_url():
    """ISP 查询地址:环境变量 RF_ISP_API_URL 可覆盖(测试用 mock)。"""
    return os.environ.get("RF_ISP_API_URL") or ISP_API_URL


# 非住宅 ISP 的判断模式(全小写,在 isp/org/asname 里子串匹配)。
# 命中任一模式即判为机房/云厂商/托管,不是家宽。
# 原则:只列"肯定不是家宽"的,宁可漏判(归为住宅)也不错杀——
# 漏判只是挑到一个机房节点,错杀会把好节点排除掉。
# SoftEther(AS36599)是 VPNGate 自己的服务器 IP,必须排除;
# 云厂商/机房 ASN 同理。家宽运营商(Kornet、Comcast、各地电信/
# 有线)不在这个表里,默认就是住宅。
DATACENTER_PATTERNS = (
    # VPNGate 自己的服务器
    "softether",
    # 云厂商
    "amazon", "aws", "google", "microsoft", "azure", "alibaba",
    "tencent cloud", "oracle cloud", "cloudflare", "akamai",
    "digitalocean", "linode", "vultr", "ovh", "hetzner", "contabo",
    "kamatera", "ionos", "choopa", "quadranet", "leaseweb",
    "psychz", "cogent", "m247", "datacamp", "cdn77", "edgecast",
    "limelight", "fastly", "stackpath", "bunny", "keycdn",
    "ramnode", "buyvm", "frantech", "hosthatch", "hostinger",
    "godaddy", "namecheap", "bluehost", "dreamhost",
    # 泛指:机房/托管/VPS
    "datacenter", "data center", "hosting", "colocation",
    "server", "vps", "cloud",
)


def classify_isp(isp, org, asname):
    """ISP 分类,返回 (类别, 原因)。
    类别: residential(住宅,家宽)、datacenter(机房/云/托管)、
          unknown(查不到,没法判断)。
    规则:isp/org/asname 任一字段命中 DATACENTER_PATTERNS 即 datacenter;
    三个字段都空或查不到即 unknown;其余默认 residential(家宽推定)。
    家宽推定是合理的:VPNGate 节点绝大多数是志愿者家里的电脑,
    只有少数是服务器/云主机。误判方向是"把机房认成住宅",而不是
    反过来,所以 pick 时还会结合实测延迟,不只看分类。
    想 refine 时往 DATACENTER_PATTERNS 里加模式,不要改默认逻辑。"""
    if not isp and not org and not asname:
        return "unknown", "查不到 ISP 信息"
    blob = " ".join(x for x in (isp, org, asname) if x).lower()
    for pat in DATACENTER_PATTERNS:
        if pat in blob:
            return "datacenter", f"命中 {pat!r}"
    return "residential", "家宽推定(未命中机房模式)"


def load_isp_cache():
    p = os.path.join(state_dir(), ISP_CACHE_FILE)
    if not os.path.exists(p):
        return {}
    try:
        with open(p) as f:
            cache = json.load(f)
        return cache if isinstance(cache, dict) else {}
    except (ValueError, OSError):
        return {}


def save_isp_cache(cache):
    p = os.path.join(state_dir(), ISP_CACHE_FILE)
    with open(p, "w") as f:
        json.dump(cache, f, indent=2, ensure_ascii=False)
    os.chmod(p, 0o600)


def lookup_isp_batch(ips):
    """批量查一批 IP 的 ISP(ip-api.com 批量接口,一次 POST 最多 100 个)。
    返回 {ip: {isp, org, as, asname, country, cls, reason}}。
    网络不通或接口报错时返回空 dict,调用方把分类当 unknown 处理,
    不因为查不到 ISP 就把节点全淘汰。"""
    ips = [ip for ip in dict.fromkeys(ips) if ip]
    if not ips:
        return {}
    cache = load_isp_cache()
    now = time.time()
    fresh = {}
    todo = []
    for ip in ips:
        hit = cache.get(ip)
        if hit and now - hit.get("updated", 0) < ISP_CACHE_TTL:
            fresh[ip] = hit
        else:
            todo.append(ip)
    if todo:
        try:
            payload = json.dumps([
                {"query": ip,
                 "fields": "status,query,isp,org,as,asname,countryCode"}
                for ip in todo]).encode("utf-8")
            req = urllib.request.Request(
                isp_api_url(), data=payload,
                headers={"Content-Type": "application/json",
                         "User-Agent": "resifive/0.2"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                rows = json.load(resp)
            # 注意:批量接口返回的行未必带 query 字段(取决于 fields 参数),
            # 行顺序与请求顺序一致,所以用位置兜底:没 query 就按顺序认领。
            if not isinstance(rows, list):
                rows = []
            for i, row in enumerate(rows):
                if not isinstance(row, dict):
                    continue
                ip = row.get("query") or (todo[i] if i < len(todo) else None)
                if not ip:
                    continue
                info = {
                    "isp": row.get("isp") or "",
                    "org": row.get("org") or "",
                    "as": row.get("as") or "",
                    "asname": row.get("asname") or "",
                    "country": row.get("countryCode") or "",
                    "updated": now,
                }
                if row.get("status") == "success":
                    cls, reason = classify_isp(info["isp"], info["org"],
                                               info["asname"])
                else:
                    cls, reason = "unknown", "ip-api 查询失败"
                info["cls"] = cls
                info["reason"] = reason
                cache[ip] = info
                fresh[ip] = info
            save_isp_cache(cache)
        except Exception as e:
            print(f"  (ISP 查询失败:{e},分类按 unknown 处理)")
    return fresh


def isp_for(ip):
    """查一个 IP 的 ISP 信息(走缓存,未命中才联网)。"""
    return lookup_isp_batch([ip]).get(ip) or {
        "isp": "", "org": "", "as": "", "asname": "", "country": "",
        "cls": "unknown", "reason": "查不到 ISP 信息"}


def isp_label(info):
    """一行显示用:住宅/机房/未知 + ISP 名。"""
    cls = info.get("cls", "unknown")
    name = info.get("isp") or info.get("org") or info.get("asname") or "-"
    mark = {"residential": "住宅", "datacenter": "机房",
            "unknown": "未知"}.get(cls, cls)
    return f"{mark}({name})"


# ------------------------------------------------------------------
# IP 积累存储(v0.2):好 IP 靠长期测试沉淀,不是一次拉完。
# 每次 list/test/pick/connect 都把节点记进 nodes.json。
# ------------------------------------------------------------------
NODES_FILE = "nodes.json"
NODES_MAX = 500  # 最多存 500 条,超了按最后见到时间淘汰(收藏的永不淘汰)


def load_nodes():
    p = os.path.join(state_dir(), NODES_FILE)
    if not os.path.exists(p):
        return {}
    try:
        with open(p) as f:
            nodes = json.load(f)
        return nodes if isinstance(nodes, dict) else {}
    except (ValueError, OSError):
        return {}


def save_nodes(nodes):
    p = os.path.join(state_dir(), NODES_FILE)
    with open(p, "w") as f:
        json.dump(nodes, f, indent=2, ensure_ascii=False)
    os.chmod(p, 0o600)


def record_node(server, measure_result=None, isp_info=None):
    """记一条节点记录(新建或更新)。measure_result 是 measure() 的
    返回(有则更新实测字段),isp_info 是 lookup_isp_batch() 的结果。
    每次见到都刷新 last_seen;实测过才刷新 last_tested/latency。"""
    nodes = load_nodes()
    ip = server["IP"]
    now = time.strftime("%Y-%m-%d %H:%M:%S")
    rec = nodes.get(ip, {
        "ip": ip, "hostname": server.get("HostName", ""),
        "country": server.get("CountryShort", ""),
        "country_long": server.get("CountryLong", ""),
        "isp": "", "isp_class": "unknown",
        "first_seen": now, "last_seen": now,
        "last_tested": "", "last_latency_ms": None,
        "last_reachable": None, "tests": 0, "successes": 0,
        "favorite": False,
    })
    rec["hostname"] = server.get("HostName", rec["hostname"])
    rec["country"] = server.get("CountryShort", rec["country"])
    rec["country_long"] = server.get("CountryLong", rec["country_long"])
    rec["last_seen"] = now
    if isp_info:
        rec["isp"] = isp_info.get("isp") or isp_info.get("org") or ""
        rec["isp_class"] = isp_info.get("cls", "unknown")
    if measure_result is not None:
        rec["last_tested"] = now
        rec["last_latency_ms"] = (measure_result["latency_ms"]
                                  if measure_result["latency_ms"] < 99999
                                  else None)
        rec["last_reachable"] = bool(measure_result["reachable"])
        rec["tests"] += 1
        if measure_result["reachable"]:
            rec["successes"] += 1
    nodes[ip] = rec
    # 超量淘汰:收藏的永不淘汰,其余按最后见到时间排,老的先走
    if len(nodes) > NODES_MAX:
        keep_fav = {k: v for k, v in nodes.items() if v.get("favorite")}
        rest = sorted((v for v in nodes.values() if not v.get("favorite")),
                      key=lambda r: r.get("last_seen", ""), reverse=True)
        nodes = keep_fav
        for r in rest[:NODES_MAX - len(keep_fav)]:
            nodes[r["ip"]] = r
    save_nodes(nodes)
    return rec


# ------------------------------------------------------------------
# 隧道 SOCKS5 代理(标准库实现,极简版)
# ------------------------------------------------------------------
# 用途:rf connect 连上 VPNGate 隧道后,在本地起一个 SOCKS5 代理,
# 监听 PORTS["tunnel_socks"]。sing-box 五合一的 outbound 走这个代理。
# v0.2.1 起代理以 nobody 身份跑,它的出站流量由策略路由打 fwmark 0x1
# 走 tun0(见 setup_policy_route),出口就是 VPNGate 节点;主默认路由
# 全程不动,管理流量(SSH、面板、Komari agent)不受影响。
# v0.2 只做无认证 CONNECT(TCP),够 sing-box 出站用;UDP associate、
# 账号密码认证是 v0.3 的事,不要在这里假装已经支持。
# 注意:这个代理只监听 127.0.0.1(本机),不对外暴露,跟 AimiliVPN
# 默认只允许本机访问一个意思。想给局域网/外网用,先在 v0.3 加白名单。

import select
import socketserver


class _Socks5Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self._handle()
        except Exception:
            pass  # 代理里单个连接出错就断开,不影响别的连接,不刷屏

    def _handle(self):
        c = self.request
        c.settimeout(30)
        # 握手:只要无认证(0x00),别的认证方式直接拒绝
        hdr = c.recv(2)
        if len(hdr) < 2 or hdr[0] != 0x05:
            return
        n = hdr[1]
        c.recv(n)
        c.sendall(b"\x05\x00")
        # 请求头:VER CMD RSV ATYP
        req = c.recv(4)
        if len(req) < 4 or req[0] != 0x05 or req[1] != 0x01:
            return
        atyp = req[3]
        if atyp == 0x01:  # IPv4
            addr = socket.inet_ntoa(c.recv(4))
        elif atyp == 0x03:  # 域名
            ln = c.recv(1)[0]
            addr = c.recv(ln).decode("utf-8", "replace")
        elif atyp == 0x04:  # IPv6
            addr = socket.inet_ntop(socket.AF_INET6, c.recv(16))
        else:
            return
        port = int.from_bytes(c.recv(2), "big")
        try:
            remote = socket.create_connection((addr, port), timeout=15)
        except Exception:
            c.sendall(b"\x05\x05\x00\x01\x00\x00\x00\x00\x00\x00")
            return
        c.sendall(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
        # 双向转发,任意一边断开就结束
        remote.settimeout(30)
        sockets = [c, remote]
        while True:
            r, _, _ = select.select(sockets, [], [], 60)
            if not r:
                break
            for s in r:
                try:
                    data = s.recv(65536)
                except Exception:
                    data = b""
                if not data:
                    c.close()
                    remote.close()
                    return
                (remote if s is c else c).sendall(data)


class SocksProxy(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def run_proxy(port):
    """前台运行 SOCKS5 代理(由 rf connect 以子进程方式启动,
    也可以直接跑来调试: python3 rf.py _proxy)。"""
    srv = SocksProxy(("127.0.0.1", port), _Socks5Handler)
    print(f"ResiFive 隧道 SOCKS5 代理监听 127.0.0.1:{port}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


# ------------------------------------------------------------------
# 状态文件:当前隧道与节点
# ------------------------------------------------------------------

def load_state():
    p = os.path.join(state_dir(), STATE_FILE)
    if not os.path.exists(p):
        return None
    try:
        with open(p) as f:
            return json.load(f)
    except (ValueError, OSError):
        return None


def save_state(st):
    p = os.path.join(state_dir(), STATE_FILE)
    with open(p, "w") as f:
        json.dump(st, f, indent=2, ensure_ascii=False)
    os.chmod(p, 0o600)


def clear_state():
    p = os.path.join(state_dir(), STATE_FILE)
    if os.path.exists(p):
        os.remove(p)


# ------------------------------------------------------------------
# 用户设置:出口模式 + CDN 优选(持久化,与连接状态分开存)
# ------------------------------------------------------------------
CONFIG_FILE = "config.json"
DEFAULT_CONFIG = {
    # 出口模式:tunnel 走 VPNGate 住宅 IP(注册用,默认);
    # direct 直连 VPS(日常用,更快)
    "exit_mode": "tunnel",
    # CDN 优选地址(VMess-WS 专用,可选):客户端改连这个 IP 进 VPS。
    # 注意:它改的是入口,不是出口 IP;出口仍由 exit_mode 决定。
    "cdn_ip": "",
    # 配套域名(SNI/Host),留空表示跟 VPS 域名相同
    "cdn_domain": "",
}


def load_config():
    """读用户设置,缺文件或字段坏了就回默认值,不崩。"""
    p = os.path.join(state_dir(), CONFIG_FILE)
    cfg = dict(DEFAULT_CONFIG)
    if os.path.exists(p):
        try:
            with open(p) as f:
                saved = json.load(f)
            if isinstance(saved, dict):
                cfg.update(saved)
        except (ValueError, OSError):
            pass
    for k, v in DEFAULT_CONFIG.items():
        cfg.setdefault(k, v)
    return cfg


def save_config(cfg):
    p = os.path.join(state_dir(), CONFIG_FILE)
    with open(p, "w") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
    os.chmod(p, 0o600)


def exit_mode_name(mode):
    return {"tunnel": "住宅 IP 出口(VPNGate 隧道)",
            "direct": "VPS 直连出口"}.get(mode, mode)


def pid_alive(pid):
    """PID 是否还在跑。"""
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except (ProcessLookupError, PermissionError, OSError):
        return False


def kill_pid(pid, name="进程"):
    """先 SIGTERM,等 3 秒,还在就 SIGKILL。返回是否已停。"""
    if not pid_alive(pid):
        return True
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return False
    for _ in range(30):
        time.sleep(0.1)
        if not pid_alive(pid):
            return True
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
    time.sleep(0.5)
    return not pid_alive(pid)


def which(cmd):
    """找可执行文件,找不到返回 None。"""
    for d in os.environ.get("PATH", "").split(os.pathsep):
        p = os.path.join(d, cmd)
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    return None


# ------------------------------------------------------------------
# 策略路由(v0.2.1):只让隧道代理流量走 tun0,管理流量走主路由。
# ------------------------------------------------------------------
# 背景:2026-12-11 面板 /api/connect 连上节点后 SSH 和面板全断,
# 只能去 RackNerd 控制台重启。病因是 openvpn 按 VPNGate 配置执行
# redirect-gateway,把默认路由切进隧道,管理流量回程走隧道死亡。
# 旧的 keep_ssh_route 只给 SSH_CLIENT 一个 IP 留 /32 直连路由,
# 面板触发时 SSH_CLIENT 为空,等于没保护——已删掉。
#
# 新做法(顺序不能反):
#   1. openvpn 加 --route-nopull --route-noexec,完全不碰路由表,
#      主默认路由全程不动,管理流量结构上就不可能断;
#   2. openvpn 起后、确认 tun0 存在,再建策略路由:
#        ip route add default dev tun0 table 100
#        ip rule add fwmark 0x1 lookup 100 priority 100
#        iptables -t mangle -A OUTPUT -m owner --uid-owner nobody \
#            -j MARK --set-mark 0x1
#   3. 隧道 SOCKS5 代理以 nobody 身份跑(Popen 的 user="nobody"),
#      只有它的出站流量被打 mark 走 tun0;其余一切(SSH、面板、
#      Komari agent、openvpn 本身)走主路由表。
#   4. disconnect 无论状态文件在不在,都清掉策略路由残留。
# 新增/删除都要幂等:建之前先清残留,删时忽略不存在的报错。
ROUTE_TABLE = 100
ROUTE_FWMARK = "0x1"
PROXY_UID = "nobody"


def _run_quiet(argv):
    """跑一条系统命令,忽略一切错误,返回码只供调用方参考。
    策略路由的建/清都走这里,删不存在的规则不报错。"""
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=10)
        return r.returncode
    except Exception:
        return -1


def cleanup_policy_route():
    """清掉策略路由的全部残留(幂等)。
    断开、连接失败、重连前都要调,保证不留脏规则。"""
    _run_quiet(["ip", "rule", "del", "fwmark", ROUTE_FWMARK,
                "lookup", str(ROUTE_TABLE), "priority", "100"])
    _run_quiet(["iptables", "-t", "mangle", "-D", "OUTPUT",
                "-m", "owner", "--uid-owner", PROXY_UID,
                "-j", "MARK", "--set-mark", ROUTE_FWMARK])
    _run_quiet(["ip", "route", "flush", "table", str(ROUTE_TABLE)])


def setup_policy_route():
    """建策略路由(幂等:先清残留再加)。
    前提:tun0 已存在(由调用方在 openvpn 起后确认)。
    三条都加上才算成功,任一失败返回 False,调用方应断开收尾。"""
    cleanup_policy_route()
    ok = True
    if _run_quiet(["ip", "route", "add", "default", "dev", "tun0",
                   "table", str(ROUTE_TABLE)]) != 0:
        ok = False
    if _run_quiet(["ip", "rule", "add", "fwmark", ROUTE_FWMARK,
                   "lookup", str(ROUTE_TABLE), "priority", "100"]) != 0:
        ok = False
    if _run_quiet(["iptables", "-t", "mangle", "-A", "OUTPUT",
                   "-m", "owner", "--uid-owner", PROXY_UID,
                   "-j", "MARK", "--set-mark", ROUTE_FWMARK]) != 0:
        ok = False
    return ok


def wait_tun0(timeout=15):
    """等 tun0 出现,出现返回 True,超时返回 False。"""
    for _ in range(int(timeout * 2)):
        try:
            r = subprocess.run(["ip", "link", "show", "tun0"],
                               capture_output=True, text=True, timeout=5)
            if r.returncode == 0 and "tun0" in r.stdout:
                return True
        except Exception:
            pass
        time.sleep(0.5)
    return False


def policy_route_active():
    """策略路由是否在位(只看 fwmark 规则在不在)。"""
    try:
        r = subprocess.run(["ip", "rule", "show"],
                           capture_output=True, text=True, timeout=5)
        return f"fwmark {ROUTE_FWMARK} lookup {ROUTE_TABLE}" in r.stdout
    except Exception:
        return False


# ------------------------------------------------------------------
# OpenVPN 隧道管理
# ------------------------------------------------------------------


def cmd_connect(args):
    """连上 VPNGate 节点:挑最优节点 -> 导出 ovpn -> 起 openvpn daemon
    -> 起隧道 SOCKS5 代理 -> 写状态文件。
    需要 root 和 openvpn。沙箱里没有 openvpn / 没有 root 时,
    会直接报清楚原因,不假装连上了。"""
    if load_state() and pid_alive((load_state() or {}).get("openvpn_pid")):
        print("已经连着一个节点了,先 rf disconnect 再连新的")
        return 1
    ovpn_bin = which("openvpn")
    if not ovpn_bin:
        print("本机没有 openvpn,先装上(见 install.sh:apt 安装 openvpn)")
        return 1
    if os.geteuid() != 0:
        print("connect 需要 root 权限(openvpn 要建 tun 设备),请用 sudo 跑")
        return 1
    if args.proto != "openvpn":
        # SoftEther/SSL-VPN 是 v0.3 的事,这里明确拒绝,不假装支持
        print(f"协议 {args.proto} 在 v0.2 里还不支持,只支持 openvpn;"
              "SSL-VPN(全球库节点)要等 v0.3 的 SoftEther 接入")
        return 2
    try:
        servers = fetch_servers(api_url(args.api_url))
    except Exception as e:
        print(f"拉不到 VPNGate 节点列表(网络不通?):{e}")
        return 1
    countries = [c.strip().upper() for c in args.country.split(",")
                 if c.strip()] or None
    ranked = rank(servers, countries, args.min_speed, args.max_ping)
    if not ranked:
        print("没有符合条件的节点,放宽条件再试")
        return 1
    # 实测前 N 个候选,按 ISP 过滤(默认只挑住宅 ISP),取延迟最低的
    residential = not args.any
    print(f"实测前 {args.test_top} 个候选节点(本机 ping + 端口)"
          f"{'(只挑住宅 ISP)' if residential else '(任何 ISP 都要)'}…")
    best, isp_map = select_best(ranked, args.test_top,
                                residential=residential)
    if best is None:
        print("实测下来没有符合条件的节点,换个国家或稍后再试")
        return 1
    server = best["server"]
    info = isp_map.get(server["IP"]) or {"cls": "unknown", "isp": ""}
    print(f"选中 {server['HostName']} {server['IP']} "
          f"({server['CountryLong']},实测延迟 {best['latency_ms']:.0f}ms"
          f"({best['latency_src']}),ISP {isp_label(info)})")
    if not args.yes:
        print("注意:连线用策略路由隔离,主默认路由不动,SSH/面板不受影响;")
        print("只有隧道代理(nobody)的流量走 tun0,出口是节点 IP。")
        ans = input("继续连线? [y/N] ").strip().lower()
        if ans not in ("y", "yes"):
            print("已取消")
            return 0
    sd = state_dir()
    ovpn_path = os.path.join(sd, OVPN_FILE)
    export_ovpn(server, ovpn_path)
    pid_file = os.path.join(sd, "openvpn.pid")
    log_file = os.path.join(sd, OPENVPN_LOG)
    # --route-nopull --route-noexec:VPNGate 配置里的 redirect-gateway
    # 会切走默认路由,这里直接压住,openvpn 完全不碰路由表。
    r = subprocess.run([ovpn_bin, "--config", ovpn_path, "--daemon",
                        "--route-nopull", "--route-noexec",
                        "--writepid", pid_file, "--log", log_file],
                       capture_output=True, text=True, timeout=15)
    if r.returncode != 0:
        print(f"openvpn 启动失败:{r.stderr.strip() or r.stdout.strip()}")
        return 1
    time.sleep(3)
    ovpn_pid = None
    try:
        with open(pid_file) as f:
            ovpn_pid = int(f.read().strip())
    except (OSError, ValueError):
        pass
    if not pid_alive(ovpn_pid):
        print("openvpn 起来后又退出了,看日志:", log_file)
        return 1
    # 策略路由:必须先确认 tun0 存在再建,顺序不能反
    if not wait_tun0():
        print("openvpn 在跑但 tun0 一直没出现,断开收尾,看日志:", log_file)
        kill_pid(ovpn_pid, "openvpn")
        return 1
    if not setup_policy_route():
        print("策略路由建失败(缺 ip/iptables 权限?),已断开 openvpn,没留脏规则")
        kill_pid(ovpn_pid, "openvpn")
        cleanup_policy_route()
        return 1
    print("策略路由已建:只有隧道代理(nobody)走 tun0,"
          "SSH/面板/Komari 走主路由,主默认路由不动")
    # 起隧道 SOCKS5 代理(子进程,跟随隧道同生死;以 nobody 身份跑,
    # 它的出站流量才会被策略路由打 mark 走 tun0。日志文件由父进程
    # root 打开传入,不受 nobody 身份影响;只绑 127.0.0.1 非特权端口)
    proxy_log = open(os.path.join(sd, PROXY_LOG), "ab")
    proxy = subprocess.Popen(
        [sys.executable, os.path.abspath(__file__), "_proxy",
         "--port", str(PORTS["tunnel_socks"])],
        stdout=proxy_log, stderr=subprocess.STDOUT,
        start_new_session=True, user=PROXY_UID)
    time.sleep(1)
    if proxy.poll() is not None:
        print("隧道 SOCKS5 代理启动失败,看日志:",
              os.path.join(sd, PROXY_LOG))
        kill_pid(ovpn_pid, "openvpn")
        cleanup_policy_route()
        return 1
    save_state({
        "node": {"ip": server["IP"], "hostname": server["HostName"],
                 "country": server["CountryShort"],
                 "country_long": server["CountryLong"],
                 "protocol": "OpenVPN"},
        "openvpn_pid": ovpn_pid,
        "proxy_pid": proxy.pid,
        "proxy_port": PORTS["tunnel_socks"],
        "policy_route": True,  # v0.2.1:策略路由已建(table 100, fwmark 0x1)
        "connected_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "ovpn": ovpn_path,
    })
    print(f"已连上 {server['IP']} ({server['CountryLong']}),"
          f"隧道 SOCKS5 代理: 127.0.0.1:{PORTS['tunnel_socks']}")
    print("下一步: rf singbox --apply 生成五合一配置并重启 sing-box")
    return 0


def cmd_status(args):
    """当前隧道与节点状态。没连就直说,不编数据。"""
    st = load_state()
    if not st:
        print("未连接(rf connect 连一个节点)")
        return 0
    ovpn_ok = pid_alive(st.get("openvpn_pid"))
    proxy_ok = pid_alive(st.get("proxy_pid"))
    node = st.get("node", {})
    print(f"节点: {node.get('hostname')} {node.get('ip')} "
          f"({node.get('country_long')}, {node.get('protocol')})")
    print(f"连上时间: {st.get('connected_at')}")
    print(f"OpenVPN 进程: {'在跑' if ovpn_ok else '已停'} "
          f"(PID {st.get('openvpn_pid')})")
    print(f"SOCKS5 代理: {'在跑' if proxy_ok else '已停'} "
          f"(127.0.0.1:{st.get('proxy_port')}, PID {st.get('proxy_pid')})")
    # 隧道接口(尽力显示,拿不到就跳过)
    try:
        r = subprocess.run(["ip", "-brief", "addr", "show", "tun0"],
                           capture_output=True, text=True, timeout=5)
        if r.stdout.strip():
            print("隧道接口:", r.stdout.strip())
    except Exception:
        pass
    print("策略路由:", "已建(fwmark 0x1 -> table 100,只有代理走 tun0)"
          if policy_route_active() else "未建")
    if not ovpn_ok and not proxy_ok:
        print("提示:隧道和代理都停了,状态文件是旧的,rf disconnect 可清理")
    return 0


def cmd_disconnect(args):
    """断开隧道:停 openvpn、停 SOCKS5 代理、清状态文件、
    清策略路由残留。无论状态文件在不在,都尽力清策略路由,
    免得上次异常退出留下的脏规则把下次连线坑了。"""
    cleanup_policy_route()
    st = load_state()
    if not st:
        print("本来就没连着,策略路由残留已清,没什么可断的")
        return 0
    ok1 = kill_pid(st.get("openvpn_pid"), "openvpn")
    ok2 = kill_pid(st.get("proxy_pid"), "SOCKS5 代理")
    clear_state()
    cleanup_policy_route()
    print("已断开" + ("(进程均已停,策略路由已清)" if ok1 and ok2 else
                     "(有个进程没停干净,看一眼 ps;策略路由已清)"))
    return 0


# ------------------------------------------------------------------
# 出口模式切换(核心功能)与 CDN 优选(VMess-WS 专用,可选)
# ------------------------------------------------------------------

def cmd_exit(args):
    """查看/切换出口模式。
    tunnel: 出口走 VPNGate 隧道,是住宅 IP,注册、解锁用它(默认)。
    direct: 出口直连 VPS,更快,日常用它。
    切换后本地 sing-box 配置会重生成,要跑 rf singbox --apply 才生效。"""
    cfg = load_config()
    mode = args.mode
    if mode is None:
        cur = cfg.get("exit_mode", "tunnel")
        print(f"当前出口: {exit_mode_name(cur)}")
        print("  tunnel: 走 VPNGate 隧道,出口是住宅 IP,注册、解锁用它")
        print("  direct: 直连 VPS,更快,日常用它")
        print(f"切换: rf exit tunnel / rf exit direct,"
              f"然后 rf singbox --apply 使生效")
        return 0
    if mode not in ("tunnel", "direct"):
        print("出口模式只认 tunnel(住宅 IP)或 direct(VPS 直连)")
        return 2
    if cfg.get("exit_mode") == mode:
        print(f"已经是{exit_mode_name(mode)}了,不用切")
        return 0
    cfg["exit_mode"] = mode
    save_config(cfg)
    # 模式变了,本地 sing-box 配置跟着重生成(只写文件,不重启服务)
    import singbox as sb
    sb.write_config(sb.generate_config(exit_mode=mode),
                    os.path.join(state_dir(), "sing-box.json"))
    print(f"已切换到{exit_mode_name(mode)}")
    print("运行 rf singbox --apply 使生效(写到 sing-box 并重启)")
    return 0


def _valid_ip_or_domain(value):
    """优选地址只认 IP 或域名,别的不要。"""
    if not value:
        return False
    try:
        socket.inet_pton(socket.AF_INET, value)
        return True
    except OSError:
        pass
    try:
        socket.inet_pton(socket.AF_INET6, value)
        return True
    except OSError:
        pass
    # 域名:字母数字、点、横线组成,至少含一个点
    if "." in value and all(
            part and all(ch.isalnum() or ch == "-" for ch in part)
            for part in value.split(".")):
        return True
    return False


def cmd_cdn(args):
    """设置 CDN 优选地址(VMess-WS 专用,可选)。
    作用:只有当 VPS IP 被墙、连不上、或者连接不稳定时才用得上,
    平时不用。客户端改连这个优选 IP 进 VPS(Host/SNI 还是域名)。
    重要:优选改的是客户端连到 VPS 的入口,不是出口 IP;
    注册时服务方看到的仍是 VPNGate 住宅出口 IP,这一点不会变。"""
    cfg = load_config()
    action = args.cdn_action or "show"
    if action == "show":
        ip = cfg.get("cdn_ip", "")
        domain = cfg.get("cdn_domain", "")
        if ip:
            print(f"CDN 优选已设置: {ip}"
                  + (f"(域名 {domain})" if domain else ""))
            print("  客户端连 VMess-WS 时改连这个 IP,Host/SNI 还是域名")
        else:
            print("CDN 优选未设置(VMess-WS 直连 VPS,平时就这样,不用设)")
        print("  设置: rf cdn set <优选IP> [--domain <域名>]")
        print("  清除: rf cdn clear")
        print("  注意:优选只改入口,不改出口 IP;注册看到的仍是住宅出口 IP")
        return 0
    if action == "clear":
        cfg["cdn_ip"] = ""
        cfg["cdn_domain"] = ""
        save_config(cfg)
        print("CDN 优选已清除,VMess-WS 恢复直连 VPS")
        return 0
    if action == "set":
        ip = args.ip
        if not _valid_ip_or_domain(ip):
            print(f"{ip!r} 不像 IP 也不像域名,请检查再设")
            return 2
        cfg["cdn_ip"] = ip
        cfg["cdn_domain"] = args.domain or ""
        save_config(cfg)
        print(f"CDN 优选已设置: {ip}"
              + (f"(域名 {args.domain})" if args.domain else ""))
        print("  客户端连 VMess-WS 时改连这个 IP,Host/SNI 还是域名")
        print("  注意:优选只改入口,不改出口 IP;注册看到的仍是住宅出口 IP")
        return 0
    print("cdn 只认 show/set/clear")
    return 2


# ------------------------------------------------------------------
# 收藏与积累查看(v0.2)
# ------------------------------------------------------------------

def cmd_fav(args):
    """收藏一个已测过的节点(IP 必须在积累库里,先跑 rf list/test/pick
    测过它才行)。收藏的节点永不被淘汰,下次 list 会标 ★。"""
    nodes = load_nodes()
    ip = args.ip
    rec = nodes.get(ip)
    if rec is None:
        print(f"{ip} 不在积累库里,先跑 rf list/test/pick 测过它再收藏")
        return 1
    if rec.get("favorite"):
        print(f"{ip} 已经收藏过了")
        return 0
    rec["favorite"] = True
    save_nodes(nodes)
    print(f"已收藏 {ip} ({rec.get('country_long', '')},"
          f"ISP {isp_label({'cls': rec.get('isp_class', 'unknown'), 'isp': rec.get('isp', '')})})")
    return 0


def cmd_unfav(args):
    """取消收藏(记录本身保留,只是不再标 ★,以后可能被淘汰)。"""
    nodes = load_nodes()
    ip = args.ip
    rec = nodes.get(ip)
    if rec is None:
        print(f"{ip} 不在积累库里,没什么可取消的")
        return 1
    if not rec.get("favorite"):
        print(f"{ip} 本来就没收藏")
        return 0
    rec["favorite"] = False
    save_nodes(nodes)
    print(f"已取消收藏 {ip}")
    return 0


def cmd_favs(args):
    """列出已积累的节点(收藏优先,再按最后见到时间排)。
    不联网,只看本地积累库——池子是慢慢攒起来的。"""
    nodes = load_nodes()
    if not nodes:
        print("还没积累任何节点,先跑一次 rf list(联网拉取)再说")
        return 1
    show_stored(nodes, only_fav=False)
    return 0


# ------------------------------------------------------------------
# list / test / pick / singbox
# ------------------------------------------------------------------

def fetch_or_die(url):
    """拉列表,失败时打印人话并返回 None。"""
    try:
        servers = fetch_servers(url)
        print(f"拉到 {len(servers)} 个节点")
        return servers
    except Exception as e:
        print(f"拉不到 VPNGate 节点列表(网络不通?):{e}")
        print("沙箱里直连 vpngate.net 会被拦,属正常;到 rn-sjc 上跑就有真数据。")
        print("离线验证可用 rf selftest。")
        return None


def parse_countries(s):
    return [c.strip().upper() for c in s.split(",") if c.strip()] or None


def cmd_list(args):
    if args.saved:
        # 只看已积累的节点(不联网):收藏优先,再按最后见到时间排
        nodes = load_nodes()
        if not nodes:
            print("还没积累任何节点,先跑一次 rf list(联网拉取)再说")
            return 1
        show_stored(nodes, only_fav=False)
        return 0
    servers = fetch_or_die(api_url(args.api_url))
    if servers is None:
        return 1
    ranked = rank(servers, parse_countries(args.country),
                  args.min_speed, args.max_ping, args.max_sessions)
    if not ranked:
        print("没有符合条件的节点,放宽条件再试")
        return 1
    nodes = load_nodes()
    # 本次见到的都记进积累库(只刷新 last_seen,不实测不改延迟)
    for s in ranked:
        record_node(s)
    nodes = load_nodes()  # 重读,拿到刚记的收藏标记
    show_table(ranked, args.top, nodes=nodes)
    # 本次没上线的已存节点:单独列一行,说明最后一次见到是什么时候
    fresh_ips = {s["IP"] for s in ranked}
    stale = [n for ip, n in nodes.items()
             if ip not in fresh_ips
             and (not args.country or n.get("country") in
                  parse_countries(args.country))]
    if stale:
        stale.sort(key=lambda n: n.get("last_seen", ""), reverse=True)
        print(f"\n已积累但本次未上线: {len(stale)} 个(前 5 个):")
        for n in stale[:5]:
            fav = "★" if n.get("favorite") else " "
            lat = (f"{n['last_latency_ms']:.0f}ms"
                   if n.get("last_latency_ms") is not None else "-")
            print(f"  {fav} {n['country']:<4} {n['ip']:<16} "
                  f"{isp_label({'cls': n.get('isp_class', 'unknown'), 'isp': n.get('isp', '')})[:28]:<28} "
                  f"最后实测 {lat} 最后见到 {n.get('last_seen', '-')}")
        print("  (看全部已积累节点: rf favs;只看已存: rf list --saved)")
    return 0


def show_stored(nodes, only_fav=False):
    """显示已积累的节点:收藏优先,再按最后见到时间排。"""
    rows = [n for n in nodes.values()
            if (not only_fav or n.get("favorite"))]
    if not rows:
        print("没有收藏的节点,rf fav <IP> 收藏一个已测过的节点")
        return
    rows.sort(key=lambda n: n.get("last_seen", ""), reverse=True)
    rows.sort(key=lambda n: not n.get("favorite"))  # 收藏排最前(稳定排序,组内仍按时间)
    print(f"{'':<2} {'国家':<4} {'IP':<16} {'ISP':<28} {'最后实测':>8} "
          f"{'成功':>5}  最后见到")
    for n in rows:
        fav = "★" if n.get("favorite") else " "
        lat = (f"{n['last_latency_ms']:.0f}ms"
               if n.get("last_latency_ms") is not None else "-")
        label = isp_label({"cls": n.get("isp_class", "unknown"),
                           "isp": n.get("isp", "")})
        ratio = f"{n.get('successes', 0)}/{n.get('tests', 0)}"
        print(f"{fav:<2} {n.get('country', ''):<4} {n['ip']:<16} "
              f"{label[:28]:<28} {lat:>8} {ratio:>5}  "
              f"{n.get('last_seen', '-')}")
    print(f"共 {len(rows)} 个节点(★=收藏,永不淘汰);"
          "节点来来去去,最后见到时间越近越可能还在。")


def cmd_test(args):
    servers = fetch_or_die(api_url(args.api_url))
    if servers is None:
        return 1
    ranked = rank(servers, parse_countries(args.country),
                  args.min_speed, args.max_ping, args.max_sessions)
    if not ranked:
        print("没有符合条件的节点,放宽条件再试")
        return 1
    cand = ranked[:args.top]
    results = []
    for s in cand:
        m = measure(s)
        results.append(m)
    # 批量查 ISP(一次请求),只查实测过的候选
    isp_map = lookup_isp_batch([m["server"]["IP"] for m in results])
    for m in results:
        s = m["server"]
        info = isp_map.get(s["IP"]) or {"cls": "unknown", "isp": ""}
        record_node(s, measure_result=m, isp_info=info)
        mark = "端口通" if m["port_ok"] else f"端口不通({m['port_detail']})"
        lat = f"{m['latency_ms']:.0f}ms({m['latency_src']})" \
            if m["latency_ms"] < 99999 else "-"
        print(f"{s['CountryShort']} {s['IP']:<16} {s['HostName']:<16} "
              f"丢包 {m['loss']} 实测延迟 {lat} {mark} "
              f"{isp_label(info)} "
              f"(CSV 标称 Ping {s['Ping']}ms)")
    return 0


def select_best(ranked, test_top=5, residential=True, verbose=True,
                scan_top=100):
    """挑最优节点(pick 和 connect 共用):
    1. 先对前 scan_top 个候选批量查 ISP(一次请求,最多 100 个),
       residential=True(默认)时先排除机房 IP,只留住宅和未知;
       --any 时不过滤,任何 ISP 都要;
    2. 对过滤后的前 test_top 个逐个本机实测(延迟+端口);
    3. 取实测延迟最低且端口通的;全被排除或全不通时返回 None。
    返回 (measure_dict, isp_map) 或 (None, isp_map)。
    顺序很关键:先按 ISP 过滤再实测,不然 Score 最高的
    全是 SoftEther 自己的服务器,实测名额全浪费在机房节点上。
    查过 ISP 的节点(无论是否实测)都记进积累库,ISP 分类也一并记下。"""
    cands = ranked[:scan_top]
    isp_map = {}
    if residential:
        isp_map = lookup_isp_batch([s["IP"] for s in cands])
        pool = []
        for s in cands:
            info = isp_map.get(s["IP"]) or {"cls": "unknown", "isp": ""}
            record_node(s, isp_info=info)
            if info.get("cls") == "datacenter":
                if verbose:
                    print(f"  {s['CountryShort']} {s['IP']:<16} "
                          f"ISP {isp_label(info)},跳过")
                continue
            pool.append(s)
        if verbose:
            print(f"  (ISP 过滤: {len(cands)} 个候选里 {len(pool)} 个"
                  f"是住宅/未知,机房的已排除)")
    else:
        pool = cands
    best = None
    results = []
    for s in pool[:test_top]:
        m = measure(s)
        results.append(m)
        if verbose:
            mark = "端口通" if m["port_ok"] else "端口不通"
            lat = f"{m['latency_ms']:.0f}ms({m['latency_src']})" \
                if m["latency_ms"] < 99999 else "-"
            info = isp_map.get(s["IP"]) or {"cls": "unknown", "isp": ""}
            print(f"  {s['CountryShort']} {s['IP']:<16} 丢包 {m['loss']} "
                  f"实测延迟 {lat} {mark} ISP {isp_label(info)}")
    reachable = [m for m in results if m["reachable"]]
    if not reachable:
        return None, isp_map
    if not residential:
        isp_map = lookup_isp_batch([m["server"]["IP"] for m in reachable])
    for m in results:
        info = isp_map.get(m["server"]["IP"]) or {
            "cls": "unknown", "isp": ""}
        record_node(m["server"], measure_result=m, isp_info=info)
    reachable.sort(key=lambda m: m["latency_ms"])
    return reachable[0], isp_map


def cmd_pick(args):
    """按实测挑最优:先按 Score 取前 N 个候选,逐个本机实测,
    再按 ISP 过滤(默认只留住宅 ISP),取延迟最低且端口通的,导出 .ovpn。
    CSV 里的 Ping/Speed 只是 VPNGate 侧的数,不做最终依据。"""
    servers = fetch_or_die(api_url(args.api_url))
    if servers is None:
        return 1
    ranked = rank(servers, parse_countries(args.country),
                  args.min_speed, args.max_ping, args.max_sessions)
    if not ranked:
        print("没有符合条件的节点,放宽条件再试")
        return 1
    residential = not args.any
    print(f"实测前 {args.test_top} 个候选"
          f"({'只挑住宅 ISP' if residential else '任何 ISP 都要'})…")
    best, isp_map = select_best(ranked, args.test_top,
                                residential=residential)
    if best is None:
        print("实测下来没有符合条件的节点"
              "(端口全不通,或住宅 ISP 的全被排除);"
              "换个国家、放宽条件,或用 --any 试试")
        return 1
    server = best["server"]
    info = isp_map.get(server["IP"]) or {"cls": "unknown", "isp": ""}
    print(f"最优: {server['HostName']} {server['IP']} "
          f"({server['CountryLong']},实测延迟 {best['latency_ms']:.0f}ms"
          f"({best['latency_src']}),"
          f"CSV {speed_mbps(server['Speed']):.0f}Mbps,"
          f"会话 {server['NumVpnSessions']},"
          f"ISP {isp_label(info)})")
    export_ovpn(server, args.out)
    print("下一步: rf connect 连上它,或 openvpn --config",
          args.out, "(需 root)")
    return 0


# ------------------------------------------------------------------
# 订阅链接:从 live 的 /etc/s-box/sb.json 生成正确链接,覆盖五合一脚本
# 生成器写坏的 jhsub.txt(空地址/null/错凭证)。五合一脚本每次改端口
# 都会重写 jhsub.txt,所以改完端口要跑 `rf ports sync` 同步并重写链接。
# ------------------------------------------------------------------
SBOX_DIR = "/etc/s-box"
SBOX_CONF = "/etc/s-box/sb.json"


def _server_ip(sbox_dir=SBOX_DIR):
    for name in ("server_ip.log", "server_ipcl.log"):
        try:
            with open(os.path.join(sbox_dir, name)) as f:
                ip = f.read().strip()
            if ip:
                return ip
        except OSError:
            continue
    return ""


def _x25519_public_key(private_b64url):
    """纯 Python X25519(RFC 7748):从 Reality 私钥推公钥。
    public.key 文件是 `sing-box generate reality-keypair` 另一次运行的
    产物,跟 credentials.json 里的私钥对不上(2026-12-11 实测错配,
    导致 VLESS Reality 握手失败);订阅链接的 pbk 必须从私钥现推,
    不能读那个文件。返回 base64url(无填充)公钥,推不出返回 ''。"""
    import base64
    p = 2 ** 255 - 19
    a24 = 121665
    try:
        k = bytearray(base64.urlsafe_b64decode(private_b64url + "=="))
        if len(k) != 32:
            return ""
    except Exception:
        return ""
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    u = 9
    x1, x2, z2, x3, z3 = u, 1, 0, u, 1
    swap = 0
    k_int = int.from_bytes(k, "little")
    for t in range(254, -1, -1):
        bit = (k_int >> t) & 1
        swap ^= bit
        if swap:
            x2, x3 = x3, x2
            z2, z3 = z3, z2
        swap = bit
        a = (x2 + z2) % p
        aa = a * a % p
        b = (x2 - z2) % p
        bb = b * b % p
        e = (aa - bb) % p
        c = (x3 + z3) % p
        d = (x3 - z3) % p
        da = d * a % p
        cb = c * b % p
        x3 = (da + cb) ** 2 % p
        z3 = x1 * (da - cb) ** 2 % p
        x2 = aa * bb % p
        z2 = e * (aa + a24 * e) % p
    if swap:
        x2, x3 = x3, x2
        z2, z3 = z3, z2
    pub = (x2 * pow(z2, p - 2, p) % p).to_bytes(32, "little")
    return base64.urlsafe_b64encode(pub).decode().rstrip("=")


def gen_subscription_links(sb_path=SBOX_CONF, out_dir=SBOX_DIR):
    """读 live sb.json,生成 5 条正确订阅链接,写 jhsub.txt 与各协议文件。
    返回 (links, error):成功时 error 为 None。"""
    import base64
    try:
        with open(sb_path) as f:
            cfg = json.load(f)
    except (OSError, ValueError) as e:
        return None, f"读 {sb_path} 失败: {e}"
    ip = _server_ip(out_dir)
    if not ip:
        return None, "拿不到服务器 IP(server_ip.log 为空)"
    by_type = {}
    for ib in cfg.get("inbounds", []):
        by_type[ib.get("type")] = ib
    links = []
    vl = by_type.get("vless")
    if vl:
        u = vl["users"][0]
        tls = vl.get("tls", {})
        real = tls.get("reality", {})
        sni = tls.get("server_name", "rn-vpn.xyg.kdns.fr")
        if real.get("enabled"):
            sid = (real.get("short_id") or [""])[0]
            # pbk 必须从私钥现推,public.key 文件是另一副密钥的公钥(已错配)
            pubkey = _x25519_public_key(real.get("private_key", ""))
            if not pubkey:
                try:
                    with open(os.path.join(out_dir, "public.key")) as f:
                        pubkey = f.read().strip()
                except OSError:
                    pubkey = ""
            links.append(
                f"vless://{u['uuid']}@{ip}:{vl['listen_port']}?encryption=none"
                f"&flow=xtls-rprx-vision&security=reality&sni={sni}&fp=chrome"
                f"&pbk={pubkey}&sid={sid}&type=tcp&headerType=none#vl-reality-rn-sjc")
        else:
            # 标准 TLS(LE 证书):v0.2.9 起 VLESS 默认走 TLS,
            # Reality 与 Xray 不兼容,见 singbox.py 的注释。
            links.append(
                f"vless://{u['uuid']}@{ip}:{vl['listen_port']}?encryption=none"
                f"&flow=xtls-rprx-vision&security=tls&sni={sni}&fp=chrome"
                f"&type=tcp&headerType=none#vl-tls-rn-sjc")
    vm = by_type.get("vmess")
    if vm:
        u = vm["users"][0]
        path = vm.get("transport", {}).get("path", "/resifive")
        obj = {"v": "2", "ps": "vm-ws-rn-sjc", "add": ip,
               "port": str(vm["listen_port"]), "id": u["uuid"], "aid": "0",
               "net": "ws", "type": "none", "host": "",
               "path": path, "tls": ""}
        links.append("vmess://" + base64.b64encode(
            json.dumps(obj, separators=(",", ":")).encode()).decode())
    # TLS 的 SNI 与是否跳过校验,取决于服务端用的哪张证书:
    # LE 证书(公开可信):SNI 用域名 rn-vpn.xyg.kdns.fr,不用跳过校验;
    # 自签证书:SNI 用 IP,尽量跳过校验(但 v2rayN 未必把参数传给 AnyTLS)。
    def _tls_sni(ib):
        crt = (ib.get("tls", {}) or {}).get("certificate_path", "")
        if "rn-vpn.xyg.kdns.fr" in crt:
            return "rn-vpn.xyg.kdns.fr", False
        return ip, True
    hy = by_type.get("hysteria2")
    if hy:
        sni, insecure = _tls_sni(hy)
        links.append(
            f"hysteria2://{hy['users'][0]['password']}@{ip}:{hy['listen_port']}"
            f"?security=tls&alpn=h3&insecure={1 if insecure else 0}"
            f"&sni={sni}#hy2-rn-sjc")
    tu = by_type.get("tuic")
    if tu:
        u = tu["users"][0]
        sni, insecure = _tls_sni(tu)
        links.append(
            f"tuic://{u['uuid']}:{u['password']}@{ip}:{tu['listen_port']}"
            f"?congestion_control=bbr&udp_relay_mode=native&alpn=h3"
            f"&sni={sni}&allow_insecure={1 if insecure else 0}#tu5-rn-sjc")
    an = by_type.get("anytls")
    if an:
        sni, insecure = _tls_sni(an)
        links.append(
            f"anytls://{an['users'][0]['password']}@{ip}:{an['listen_port']}"
            f"?allow_insecure={1 if insecure else 0}&sni={sni}#anytls-rn-sjc")
    if len(links) != 5:
        return None, f"只拼出 {len(links)}/5 条,sb.json 里入站不全"
    files = {"jhsub.txt": links,
             "vl_reality.txt": links[0:1], "vm_ws_tls.txt": links[1:2],
             "hy2.txt": links[2:3], "tuic5.txt": links[3:4],
             "an.txt": links[4:5]}
    try:
        for name, ls in files.items():
            with open(os.path.join(out_dir, name), "w") as f:
                f.write("\n".join(ls) + "\n")
    except OSError as e:
        return None, f"写订阅文件失败: {e}"
    # 订阅 URL 实际 serving 的是 /root/websbox/<uuid>/jhsub.txt,
    # 它是个指向 /etc/s-box/jhsub.txt 的软链;五合一脚本每次运行都会
    # 把 /etc/s-box/jhsub.txt 写坏。把软链改指到 ResiFive 自己的
    # subscription.txt(脚本碰不到),这里顺手也写一份,URL 永不被污染。
    try:
        sub_path = os.path.join(state_dir(), "subscription.txt")
        with open(sub_path, "w") as f:
            f.write("\n".join(links) + "\n")
    except OSError:
        pass
    return links, None


def cmd_subfix(args):
    """只重写订阅链接(从 live sb.json 生成),不碰配置与服务。
    五合一脚本改端口后链接被写坏时,跑它修复。"""
    links, err = gen_subscription_links()
    if err:
        print(f"订阅链接生成失败: {err}")
        return 1
    print(f"订阅链接已重写: {len(links)} 条,地址与凭证均按 live 配置生成")
    return 0


def cmd_ports(args):
    """ports sync:把五合一脚本改好的端口(sb11/sb10.json)同步进 ResiFive,
    再重载配置、重启 sing-box 并重写订阅链接。用法: rf ports sync。"""
    if getattr(args, "ports_action", None) != "sync":
        print("用法: rf ports sync")
        print("  先在五合一脚本里改好端口,再跑它同步生效并重写订阅链接。")
        return 2
    ports = {}
    src = None
    for p in ("/etc/s-box/sb11.json", "/etc/s-box/sb10.json"):
        try:
            with open(p) as f:
                c = json.load(f)
            m = {}
            for ib in c.get("inbounds", []):
                m[ib.get("type")] = ib.get("listen_port")
            if len(m) >= 5 and all(m.get(t) for t in
                    ("vless", "vmess", "hysteria2", "tuic", "anytls")):
                ports = m
                src = p
                break
        except (OSError, ValueError):
            continue
    if not ports:
        print("没在 /etc/s-box/sb11.json 或 sb10.json 里找到 5 个入站端口;"
              "先在五合一脚本里改好端口再跑 rf ports sync")
        return 1
    override = {"vless_reality": ports["vless"], "vmess_ws": ports["vmess"],
                "hysteria2": ports["hysteria2"], "tuic": ports["tuic"],
                "anytls": ports["anytls"]}
    opath = os.path.join(state_dir(), "ports.json")
    with open(opath, "w") as f:
        json.dump(override, f, indent=2)
    print(f"端口已从 {src} 同步: VLESS {override['vless_reality']}, "
          f"VMess {override['vmess_ws']}, Hy2 {override['hysteria2']}, "
          f"TUIC {override['tuic']}, AnyTLS {override['anytls']}")
    ns = argparse.Namespace(out=None, apply=True, exit=None)
    rc = cmd_singbox(ns)
    if rc != 0:
        return rc
    links, err = gen_subscription_links()
    if err:
        print(f"配置已生效,但订阅链接生成失败: {err}")
        return 1
    print(f"订阅链接已重写: {len(links)} 条,刷新订阅即可拿到 5 个节点")
    return 0


def cmd_singbox(args):
    """生成 sing-box 五合一配置,见 singbox.py。
    出口模式默认读 config.json(由 rf exit 切换),--exit 可临时覆盖。
    CDN 优选如果设了,这里会把客户端连法打印出来(配置本身不用改)。
    --apply 会写到系统路径并尝试重启 sing-box 服务(需 root,
    沙箱里只写文件,不重启)。"""
    import singbox as sb
    cfg = load_config()
    mode = args.exit or cfg.get("exit_mode", "tunnel")
    if mode not in ("tunnel", "direct"):
        print("出口模式只认 tunnel(住宅 IP)或 direct(VPS 直连)")
        return 2
    cfg_sb = sb.generate_config(exit_mode=mode)
    out = args.out or os.path.join(state_dir(), "sing-box.json")
    sb.write_config(cfg_sb, out)
    print(f"五合一配置已生成: {out} (出口模式: {exit_mode_name(mode)})")
    print("  入站: VLESS Reality :%d, VMess WS :%d, Hysteria2 :%d,"
          " TUIC :%d, AnyTLS :%d" % (
              sb.PORTS["vless_reality"], sb.PORTS["vmess_ws"],
              sb.PORTS["hysteria2"], sb.PORTS["tuic"], sb.PORTS["anytls"]))
    if mode == "tunnel":
        print(f"  出站: 默认走 SOCKS5 127.0.0.1:{sb.PORTS['tunnel_socks']}"
              "(隧道代理),出口是 VPNGate 住宅 IP;局域网/面板地址直连")
    else:
        print("  出站: 默认直连 VPS(日常更快);局域网/面板地址直连;"
              "想走住宅 IP 就 rf exit tunnel")
    cdn_ip = cfg.get("cdn_ip", "")
    if cdn_ip:
        print(f"  CDN 优选已设: VMess-WS 客户端改连 {cdn_ip}"
              + (f"(域名 {cfg.get('cdn_domain')})" if cfg.get("cdn_domain") else "")
              + ",Host/SNI 还是域名;注意优选只改入口,不改出口 IP")
    else:
        print("  CDN 优选未设: VMess-WS 直连 VPS(平时就这样);"
              "VPS IP 被墙/不稳定时才用 rf cdn set 设优选 IP")
    print(f"  Reality 公钥需用 sing-box 生成:"
          f" sing-box generate reality-keypair (v0.3 会自动印客户端链接)")
    if args.apply:
        import shutil
        target = "/etc/s-box/sb.json"  # sing-box-yg 的配置路径
        if os.geteuid() != 0:
            print(f"--apply 需要 root 才能写 {target},请用 sudo 跑")
            return 1
        shutil.copy(out, target)
        r = subprocess.run(["systemctl", "restart", "sing-box"],
                           capture_output=True, text=True, timeout=20)
        if r.returncode == 0:
            print(f"已写入 {target} 并重启 sing-box")
        else:
            print(f"已写入 {target},但重启 sing-box 失败:"
                  f"{r.stderr.strip() or 'sing-box 服务不存在?'}")
            return 1
        # 配置生效后顺手重写订阅链接,免得五合一脚本的坏链接还挂在订阅上
        links, err = gen_subscription_links()
        if err:
            print(f"订阅链接重写失败: {err}")
        else:
            print(f"订阅链接已重写: {len(links)} 条")
    return 0


# ------------------------------------------------------------------
# selftest:离线自测(不联网,沙箱里也能跑)
# ------------------------------------------------------------------

def cmd_selftest(args):
    """离线自测:CSV 解析/排序/导出 ovpn、端口探测、SOCKS5 代理、
    sing-box 配置生成,全部用本机回环,不碰外网。"""
    ok = 0

    # 1. 解析与排序(内置样例,2026-12-10 实测字段值)
    servers = parse_csv(SAMPLE_CSV)
    assert len(servers) == 2, f"期望 2 行,实际 {len(servers)}"
    assert servers[0]["IP"] == "219.100.37.211"
    assert servers[0]["Ping"] == 26
    assert servers[0]["Speed"] == 318972083
    assert servers[0]["CountryShort"] == "JP"
    ranked = rank(servers)
    assert ranked[0]["HostName"] == "public-vpn-197"
    ok += 1
    print("[1/8] CSV 解析/排序通过")

    # 2. 导出 ovpn
    export_ovpn(ranked[0], "/tmp/rf-selftest.ovpn")
    with open("/tmp/rf-selftest.ovpn") as f:
        assert "remote 219.100.37.211 443" in f.read()
    host, port = ovpn_remote(decode_ovpn(ranked[0]))
    assert (host, port) == ("219.100.37.211", 443)
    ok += 1
    print("[2/8] ovpn 导出/remote 解析通过")

    # 3. 端口探测:本机起一个监听,探测应通;关掉后应不通
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    test_port = srv.getsockname()[1]
    good, _ = tcp_check("127.0.0.1", test_port)
    assert good, "本机监听端口应探测通过"
    srv.close()
    bad, _ = tcp_check("127.0.0.1", test_port)
    assert not bad, "已关闭端口应探测不通"
    ok += 1
    print("[3/8] TCP 端口探测通过")

    # 4. SOCKS5 代理:起一个回环目标服务,经代理 CONNECT 过去,
    #    发一句话应原样回来
    echo = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    echo.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    echo.bind(("127.0.0.1", 0))
    echo.listen(1)
    echo_port = echo.getsockname()[1]
    import threading

    def echo_loop():
        conn, _ = echo.accept()
        data = conn.recv(1024)
        conn.sendall(b"echo:" + data)
        conn.close()
        echo.close()

    threading.Thread(target=echo_loop, daemon=True).start()
    proxy = SocksProxy(("127.0.0.1", 0), _Socks5Handler)
    proxy_port = proxy.server_address[1]
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    cli = socket.create_connection(("127.0.0.1", proxy_port), timeout=5)
    cli.sendall(b"\x05\x01\x00")          # 握手:只要无认证
    assert cli.recv(2) == b"\x05\x00"
    cli.sendall(b"\x05\x01\x00\x01\x7f\x00\x00\x01" +
                echo_port.to_bytes(2, "big"))
    resp = cli.recv(10)
    assert resp[1] == 0x00, f"SOCKS5 CONNECT 应成功,得到 {resp!r}"
    cli.sendall(b"hello")
    assert cli.recv(1024) == b"echo:hello"
    cli.close()
    proxy.shutdown()
    ok += 1
    print("[4/8] SOCKS5 代理 CONNECT 转发通过")

    # 5. sing-box 配置生成:JSON 合法、5 个入站齐全、端口是冻结常量
    import singbox as sb
    cfg = sb.generate_config()
    assert len(cfg["inbounds"]) == 5, "应有 5 个协议入站"
    assert {i["type"] for i in cfg["inbounds"]} == {
        "vless", "vmess", "hysteria2", "tuic", "anytls"}
    ports = sorted(i["listen_port"] for i in cfg["inbounds"])
    assert ports == sorted([sb.PORTS["vless_reality"], sb.PORTS["vmess_ws"],
                            sb.PORTS["hysteria2"], sb.PORTS["tuic"],
                            sb.PORTS["anytls"]]), "入站端口必须是冻结常量"
    outs = {o["tag"]: o for o in cfg["outbounds"]}
    assert outs["tunnel"]["type"] == "socks"
    assert outs["tunnel"]["server_port"] == sb.PORTS["tunnel_socks"]
    sb.write_config(cfg, "/tmp/rf-selftest-singbox.json")
    with open("/tmp/rf-selftest-singbox.json") as f:
        json.load(f)  # 能解析即合法 JSON
    ok += 1
    print("[5/8] sing-box 五合一配置生成通过")

    # 6. 出口模式 + CDN 设置:用临时状态目录,不碰真实设置
    import shutil
    import tempfile
    tmpd = tempfile.mkdtemp(prefix="rf-selftest-")
    os.environ["RF_STATE_DIR"] = tmpd
    try:
        cfg0 = load_config()
        assert cfg0["exit_mode"] == "tunnel" and cfg0["cdn_ip"] == "", \
            "默认应是住宅 IP 出口、CDN 未设"
        ns = argparse.Namespace(mode="direct")
        assert cmd_exit(ns) == 0
        assert load_config()["exit_mode"] == "direct"
        with open(os.path.join(tmpd, "sing-box.json")) as f:
            assert json.load(f)["route"]["final"] == "direct"
        ns = argparse.Namespace(mode="tunnel")
        assert cmd_exit(ns) == 0
        with open(os.path.join(tmpd, "sing-box.json")) as f:
            assert json.load(f)["route"]["final"] == "tunnel"
        ns = argparse.Namespace(cdn_action="set", ip="104.16.0.1",
                                domain="example.com")
        assert cmd_cdn(ns) == 0
        assert load_config()["cdn_ip"] == "104.16.0.1"
        ns = argparse.Namespace(cdn_action="set", ip="不是IP", domain="")
        assert cmd_cdn(ns) == 2
        ns = argparse.Namespace(cdn_action="clear")
        assert cmd_cdn(ns) == 0
        assert load_config()["cdn_ip"] == ""
        assert sb.generate_config(exit_mode="direct")["route"]["final"] == "direct"
        assert sb.generate_config(exit_mode="tunnel")["route"]["final"] == "tunnel"
    finally:
        shutil.rmtree(tmpd, ignore_errors=True)
        os.environ.pop("RF_STATE_DIR", None)
    ok += 1
    print("[6/8] 出口切换 + CDN 设置通过")

    # 7. ISP 分类(纯逻辑,不联网):SoftEther/云厂商判机房,家宽判住宅,
    #    查不到判未知;缓存读写一轮
    assert classify_isp("SoftEther", "", "AS36599 SoftEther")[0] == "datacenter"
    assert classify_isp("Amazon.com, Inc.", "", "AMAZON-02")[0] == "datacenter"
    assert classify_isp("Google LLC", "", "GOOGLE")[0] == "datacenter"
    assert classify_isp("Korea Telecom", "Kornet", "KORNET")[0] == "residential"
    assert classify_isp("Comcast Cable Communications", "", "COMCAST-7922")[0] == "residential"
    assert classify_isp("", "", "")[0] == "unknown"
    tmpd = tempfile.mkdtemp(prefix="rf-selftest-isp-")
    os.environ["RF_STATE_DIR"] = tmpd
    try:
        cache = {"1.2.3.4": {"isp": "SoftEther", "org": "", "as": "",
                             "asname": "", "country": "JP",
                             "cls": "datacenter", "reason": "命中 'softether'",
                             "updated": time.time()}}
        save_isp_cache(cache)
        assert load_isp_cache()["1.2.3.4"]["cls"] == "datacenter"
        # 缓存命中时不联网:把 API 地址指到不存在的本地端口,应直接返回缓存
        os.environ["RF_ISP_API_URL"] = "http://127.0.0.1:1/batch"
        got = lookup_isp_batch(["1.2.3.4"])
        assert got["1.2.3.4"]["cls"] == "datacenter", "缓存命中不应联网"
    finally:
        shutil.rmtree(tmpd, ignore_errors=True)
        os.environ.pop("RF_STATE_DIR", None)
        os.environ.pop("RF_ISP_API_URL", None)
    ok += 1
    print("[7/8] ISP 分类 + 缓存通过")

    # 8. 积累库 + 收藏:记节点、查 ISP 分类、收藏/取消收藏、
    #    淘汰时收藏永不丢;全程用临时状态目录,不碰真实设置
    tmpd = tempfile.mkdtemp(prefix="rf-selftest-nodes-")
    os.environ["RF_STATE_DIR"] = tmpd
    try:
        servers = parse_csv(SAMPLE_CSV)
        assert load_nodes() == {}, "新目录应为空库"
        rec = record_node(servers[0])
        assert rec["ip"] == "219.100.37.211" and rec["tests"] == 0
        assert rec["favorite"] is False
        fake_m = {"latency_ms": 102.0, "reachable": True}
        rec = record_node(servers[0], measure_result=fake_m,
                          isp_info={"isp": "SoftEther", "cls": "datacenter"})
        assert rec["tests"] == 1 and rec["successes"] == 1
        assert rec["last_latency_ms"] == 102.0
        assert rec["isp_class"] == "datacenter"
        ns = argparse.Namespace(ip="219.100.37.211")
        assert cmd_fav(ns) == 0
        assert load_nodes()["219.100.37.211"]["favorite"] is True
        ns = argparse.Namespace(ip="8.8.8.8")
        assert cmd_fav(ns) == 1, "不在库里的 IP 收藏应失败"
        assert cmd_favs(argparse.Namespace()) == 0
        ns = argparse.Namespace(ip="219.100.37.211")
        assert cmd_unfav(ns) == 0
        assert load_nodes()["219.100.37.211"]["favorite"] is False
        # select_best 的过滤逻辑:机房节点被排除,住宅节点留下
        m_res = {"server": servers[0], "latency_ms": 50.0,
                 "reachable": True, "loss": "0%", "avg": "50 ms",
                 "port_ok": True, "port_detail": "50ms", "tcp_ms": 50.0,
                 "latency_src": "ping", "avg_ms": 50.0}
        m_dc = {"server": servers[1], "latency_ms": 10.0,
                "reachable": True, "loss": "0%", "avg": "10 ms",
                "port_ok": True, "port_detail": "10ms", "tcp_ms": 10.0,
                "latency_src": "ping", "avg_ms": 10.0}
        # 用缓存喂 ISP:servers[0] 住宅、servers[1] 机房,验证过滤
        save_isp_cache({
            "219.100.37.211": {"isp": "Kornet", "org": "", "as": "",
                               "asname": "", "country": "JP",
                               "cls": "residential", "reason": "",
                               "updated": time.time()},
            "219.100.37.56": {"isp": "SoftEther", "org": "", "as": "",
                              "asname": "", "country": "JP",
                              "cls": "datacenter", "reason": "",
                              "updated": time.time()},
        })
        # monkeypatch measure,让 select_best 用固定实测结果
        orig_measure = globals()["measure"]
        seq = iter([m_res, m_dc])

        def fake_measure(s):
            return next(seq)
        globals()["measure"] = fake_measure
        try:
            best, _ = select_best([servers[0], servers[1]], test_top=2,
                                  residential=True, verbose=False)
            assert best is not None and best["server"]["IP"] == "219.100.37.211", \
                "住宅模式应排除延迟更低的机房节点,选住宅节点"
            seq = iter([m_res, m_dc])
            best, _ = select_best([servers[0], servers[1]], test_top=2,
                                  residential=False, verbose=False)
            assert best is not None and best["server"]["IP"] == "219.100.37.56", \
                "--any 模式应选延迟最低的(机房节点)"
        finally:
            globals()["measure"] = orig_measure
    finally:
        shutil.rmtree(tmpd, ignore_errors=True)
        os.environ.pop("RF_STATE_DIR", None)
    ok += 1
    print("[8/8] 积累库 + 收藏 + ISP 挑节点通过")

    print(f"selftest 通过:{ok}/8 项,解析/导出/探测/代理/配置/出口/CDN/ISP/积累 均正常")
    return 0


# ------------------------------------------------------------------
# 入口
# ------------------------------------------------------------------

def build_parser():
    ap = argparse.ArgumentParser(
        prog="rf", description="ResiFive:VPNGate 住宅 IP + sing-box 五合一")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(p):
        p.add_argument("--country", default="",
                       help="国家代码,逗号分隔,如 JP,KR,US(默认不限)")
        p.add_argument("--top", type=int, default=10)
        p.add_argument("--min-speed", type=int, default=0,
                       help="最低速度,单位 bps,如 50000000 表示 50Mbps")
        p.add_argument("--max-ping", type=int, default=9999)
        p.add_argument("--max-sessions", type=int, default=9999)
        p.add_argument("--api-url", default=None,
                       help="VPNGate 接口地址(默认官方接口,测试可指本地 mock)")

    for name in ("list", "test"):
        p = sub.add_parser(name, help={"list": "列出候选节点(★=收藏,·=已在积累库)",
                                       "test": "本机实测延迟与端口"}[name])
        common(p)
        if name == "list":
            p.add_argument("--saved", action="store_true",
                           help="只看已积累的节点(不联网)")
    p = sub.add_parser("pick", help="按实测挑最优节点并导出 ovpn(默认只挑住宅 ISP)")
    common(p)
    p.add_argument("--out", default="node.ovpn")
    p.add_argument("--test-top", type=int, default=5,
                   help="实测前几个候选(默认 5)")
    p.add_argument("--residential", action="store_true", default=True,
                   help="只挑住宅 ISP 的节点(默认)")
    p.add_argument("--any", action="store_true",
                   help="任何 ISP 都要(包括机房 IP)")

    p = sub.add_parser("connect", help="连上 VPNGate 节点(需 root,默认只挑住宅 ISP)")
    p.add_argument("--country", default="")
    p.add_argument("--min-speed", type=int, default=0)
    p.add_argument("--max-ping", type=int, default=9999)
    p.add_argument("--test-top", type=int, default=5)
    p.add_argument("--proto", default="openvpn",
                   help="隧道协议,目前只支持 openvpn")
    p.add_argument("--api-url", default=None)
    p.add_argument("--yes", action="store_true", help="跳过连线前确认")
    p.add_argument("--residential", action="store_true", default=True,
                   help="只挑住宅 ISP 的节点(默认)")
    p.add_argument("--any", action="store_true",
                   help="任何 ISP 都要(包括机房 IP)")

    sub.add_parser("status", help="当前隧道与节点状态")
    sub.add_parser("disconnect", help="断开隧道")

    p = sub.add_parser("singbox", help="生成 sing-box 五合一配置")
    p.add_argument("--out", default=None)
    p.add_argument("--apply", action="store_true",
                   help="写到 /etc/s-box/sb.json 并重启 sing-box(需 root)")
    p.add_argument("--exit", default=None, choices=["tunnel", "direct"],
                   help="临时覆盖出口模式(默认读 config.json)")

    p = sub.add_parser("ports", help="同步五合一脚本改好的端口并生效")
    p.add_argument("ports_action", nargs="?", default=None,
                   help="sync: 从 sb11/sb10.json 读端口,同步并重载、重写订阅链接")
    sub.add_parser("subfix", help="只重写订阅链接(从 live 配置生成,不碰服务)")

    p = sub.add_parser("exit", help="查看/切换出口模式: tunnel 住宅 IP / direct VPS 直连")
    p.add_argument("mode", nargs="?", default=None,
                   help="tunnel 或 direct,不填只查看当前模式")

    p = sub.add_parser("cdn", help="设置 CDN 优选地址 (VMess-WS 专用，可选)")
    cdn_sub = p.add_subparsers(dest="cdn_action")
    cdn_sub.add_parser("show", help="显示当前 CDN 优选设置")
    ps = cdn_sub.add_parser("set", help="设置 CDN 优选地址")
    ps.add_argument("ip", help="优选 IP(客户端改连这个 IP 进 VPS)")
    ps.add_argument("--domain", default="", help="配套域名(SNI/Host)")
    cdn_sub.add_parser("clear", help="清除 CDN 优选设置")

    p = sub.add_parser("fav", help="收藏一个已测过的节点(IP 须在积累库里)")
    p.add_argument("ip", help="节点 IP,如 219.100.37.194")
    p = sub.add_parser("unfav", help="取消收藏一个节点")
    p.add_argument("ip", help="节点 IP")
    sub.add_parser("favs", help="列出已积累的节点(收藏优先,不联网)")

    sub.add_parser("selftest", help="离线自测(不联网)")
    p = sub.add_parser("_proxy", help=argparse.SUPPRESS)
    p.add_argument("--port", type=int, default=PORTS["tunnel_socks"])
    return ap


def main():
    args = build_parser().parse_args()
    if args.cmd == "list":
        return cmd_list(args)
    if args.cmd == "test":
        return cmd_test(args)
    if args.cmd == "pick":
        return cmd_pick(args)
    if args.cmd == "connect":
        return cmd_connect(args)
    if args.cmd == "status":
        return cmd_status(args)
    if args.cmd == "disconnect":
        return cmd_disconnect(args)
    if args.cmd == "singbox":
        return cmd_singbox(args)
    if args.cmd == "ports":
        return cmd_ports(args)
    if args.cmd == "subfix":
        return cmd_subfix(args)
    if args.cmd == "exit":
        return cmd_exit(args)
    if args.cmd == "cdn":
        return cmd_cdn(args)
    if args.cmd == "fav":
        return cmd_fav(args)
    if args.cmd == "unfav":
        return cmd_unfav(args)
    if args.cmd == "favs":
        return cmd_favs(args)
    if args.cmd == "selftest":
        return cmd_selftest(args)
    if args.cmd == "_proxy":
        run_proxy(args.port)
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
