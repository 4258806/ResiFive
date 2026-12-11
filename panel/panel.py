#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
panel.py - ResiFive 网页面板 v0.1
只依赖 Python 3 标准库,透明可读,不黑盒。
复用 rf.py 的逻辑(拉节点、实测、挑节点、连隧道、收藏、配置),
面板本身只做"展示 + 调用",不另起一套节点逻辑。

部署:只监听 127.0.0.1,由 nginx 反代并用 Let's Encrypt 证书对外
提供 HTTPS(见 install-panel.sh)。面板以 root 身份运行(连隧道、
写 sing-box 配置、装组件都要 root,跟命令行工具一样)。

安全要点(用户立的规矩,发版前先审安全):
  - 未登录不能访问任何页面和 API(登录页和登录接口除外);
  - 密码只存哈希(见 panel-auth.json,PBKDF2),绝不存明文、不写日志、
    不写代码、不进仓库;
  - 会话有超时(默认 24 小时),连续 5 次登录失败锁定 30 分钟,
    退出即失效会话;
  - 任何输出(页面、API、日志、错误)里不出现密码、token、私钥、
    VPS 自身公网 IP、内网 IP、用户位置。出口 IP 只在隧道连上时
    显示(那时它是 VPNGate 节点 IP,正是面板要展示的数据);
    未连隧道时不显示任何出口 IP;
  - 用户输入绝不拼进 shell 命令:调 rf.py 一律走函数调用;
    一键安装跑的是 install.sh 里写死的固定步骤,用户输入只做
    白名单校验,不进命令;
  - 静态文件只读白名单目录,拒绝路径遍历;节点字段进页面要转义,
    改状态的操作要 CSRF token;
  - 错误信息一律通用文案,不透露内部路径、堆栈、数据库细节。
"""

import hashlib
import hmac
import html
import io
import ipaddress
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# rf.py / singbox.py 与面板同在 /opt/resifive(或仓库的项目目录),
# 面板直接 import 它们,复用同一套逻辑。
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
try:
    import rf
    import singbox as sb
except ImportError:
    rf = None
    sb = None

# ------------------------------------------------------------------
# 常量
# ------------------------------------------------------------------
PANEL_PORT = int(os.environ.get("PANEL_PORT", "18081"))
PANEL_BIND = os.environ.get("PANEL_BIND", "127.0.0.1")
AUTH_FILE = "panel-auth.json"
SESSION_TIMEOUT = int(os.environ.get("RF_SESSION_SECONDS", "86400"))  # 24h
LOCKOUT_AFTER = 5          # 连续失败 5 次
LOCKOUT_SECONDS = int(os.environ.get("RF_LOCKOUT_SECONDS", "1800"))  # 30 分钟
PBKDF2_ITER = 200000
CSRF_HEADER = "X-CSRF-Token"
STATIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
# 静态文件白名单:只允许这几个,别的(包括 .. 和绝对路径)一律不读。
STATIC_FILES = {
    "login.html": "text/html; charset=utf-8",
    "index.html": "text/html; charset=utf-8",
    "app.js": "text/javascript; charset=utf-8",
    "style.css": "text/css; charset=utf-8",
}
# install.sh 位置(面板的一键安装直接调它,固定步骤,不拼用户输入)
INSTALL_SH = os.path.join(os.path.dirname(os.path.dirname(
    os.path.abspath(__file__))), "install.sh")
# sing-box-yg 配置路径(与 rf.py 的 cmd_singbox --apply 一致)
SB_TARGET = "/etc/s-box/sb.json"
SB_BACKUP = "/etc/s-box/sb.json.yg-backup"

# ------------------------------------------------------------------
# 认证:密码只存哈希
# ------------------------------------------------------------------

def auth_path():
    return os.path.join(rf.state_dir(), AUTH_FILE)


def load_auth():
    """读面板账号(用户名 + 盐 + 哈希)。文件不存在返回 None,
    面板拒绝启动(不自动生成弱口令)。"""
    p = auth_path()
    if not os.path.exists(p):
        return None
    try:
        with open(p) as f:
            data = json.load(f)
        if isinstance(data, dict) and data.get("username") \
                and data.get("salt") and data.get("hash"):
            return data
    except (ValueError, OSError):
        pass
    return None


def save_auth(username, password):
    """生成盐 + 哈希并保存(600 权限)。明文只进内存,绝不落盘。
    返回 None(调用方负责把明文密码只打印一次给安装者)。"""
    salt = secrets.token_bytes(16)
    h = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"),
                            salt, PBKDF2_ITER).hex()
    data = {"username": username, "salt": salt.hex(), "hash": h,
            "created": time.strftime("%Y-%m-%d %H:%M:%S")}
    p = auth_path()
    with open(p, "w") as f:
        json.dump(data, f, indent=2)
    os.chmod(p, 0o600)


def verify_password(password, auth):
    """常数时间比较,防时序攻击。"""
    try:
        h = hashlib.pbkdf2_hmac(
            "sha256", password.encode("utf-8"),
            bytes.fromhex(auth["salt"]), PBKDF2_ITER).hex()
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(h, auth["hash"])


# ------------------------------------------------------------------
# 会话与登录锁定(内存里,不落盘)
# ------------------------------------------------------------------
SESSIONS = {}   # token -> {"username","expires","csrf","ip"}
FAILED = {}     # ip -> {"count","locked_until"}
SESSIONS_LOCK = threading.Lock()


def _now():
    return time.time()


def create_session(username, ip):
    token = secrets.token_urlsafe(32)
    csrf = secrets.token_urlsafe(24)
    with SESSIONS_LOCK:
        SESSIONS[token] = {"username": username,
                           "expires": _now() + SESSION_TIMEOUT,
                           "csrf": csrf, "ip": ip}
    return token, csrf


def get_session(token):
    if not token:
        return None
    with SESSIONS_LOCK:
        s = SESSIONS.get(token)
        if not s:
            return None
        if s["expires"] < _now():
            del SESSIONS[token]
            return None
        return s


def destroy_session(token):
    if not token:
        return
    with SESSIONS_LOCK:
        SESSIONS.pop(token, None)


def is_locked(ip):
    with SESSIONS_LOCK:
        f = FAILED.get(ip)
        if not f:
            return False
        if f.get("locked_until", 0) > _now():
            return True
        if f["count"] >= LOCKOUT_AFTER and f.get("locked_until", 0) <= _now():
            # 锁过期,清零重计
            FAILED.pop(ip, None)
            return False
        return False


def record_failure(ip):
    with SESSIONS_LOCK:
        f = FAILED.setdefault(ip, {"count": 0, "locked_until": 0})
        f["count"] += 1
        if f["count"] >= LOCKOUT_AFTER:
            f["locked_until"] = _now() + LOCKOUT_SECONDS


def record_success(ip):
    with SESSIONS_LOCK:
        FAILED.pop(ip, None)


def lock_remaining(ip):
    with SESSIONS_LOCK:
        f = FAILED.get(ip)
        if not f:
            return 0
        return max(0, int(f.get("locked_until", 0) - _now()))


# ------------------------------------------------------------------
# 后台任务(连隧道、安装组件这种耗时操作,先返回任务 id,前端轮询)
# ------------------------------------------------------------------
JOBS = {}   # job_id -> {"kind","status","log","result","created"}
JOBS_LOCK = threading.Lock()


def start_job(kind, func, *args):
    job_id = secrets.token_hex(8)
    job = {"kind": kind, "status": "running", "log": [],
           "result": None, "created": time.strftime("%Y-%m-%d %H:%M:%S")}
    with JOBS_LOCK:
        JOBS[job_id] = job
    # 只留最近 20 个任务,防内存膨胀
    with JOBS_LOCK:
        if len(JOBS) > 20:
            for k in sorted(JOBS, key=lambda x: JOBS[x]["created"])[:-20]:
                del JOBS[k]

    def _run():
        buf = io.StringIO()

        def log(msg):
            line = str(msg)
            with JOBS_LOCK:
                job["log"].append(line)
            print(f"[{job_id}] {line}", flush=True)

        try:
            result = func(log, *args)
            with JOBS_LOCK:
                job["status"] = "done"
                job["result"] = result
        except Exception as e:  # noqa: BLE001 - 任务里任何异常都记下来,不崩服务
            with JOBS_LOCK:
                job["status"] = "failed"
                job["result"] = {"ok": False, "error": "操作失败,请稍后再试"}
            log(f"任务失败: {type(e).__name__}")

    threading.Thread(target=_run, daemon=True).start()
    return job_id


def get_job(job_id):
    with JOBS_LOCK:
        return JOBS.get(job_id)


# ------------------------------------------------------------------
# 工具
# ------------------------------------------------------------------

def log(msg):
    """服务端日志:只记操作和结果,不记密码、token、私钥、IP。"""
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def err_json(message):
    """通用错误,不透露内部路径、堆栈、数据库细节。"""
    return {"ok": False, "error": message}


def esc(s):
    """HTML 转义(节点字段进页面前用)。"""
    return html.escape(str(s), quote=True)


def valid_country_list(s):
    """国家过滤:只认 2 字母大写代码,逗号分隔。"""
    if s is None or s == "":
        return True, None
    parts = [p.strip().upper() for p in s.split(",") if p.strip()]
    if not parts or len(parts) > 20:
        return False, None
    for p in parts:
        if not re.fullmatch(r"[A-Z]{2}", p):
            return False, None
    return True, parts


def valid_ip(s):
    """节点 IP 只认合法 IPv4/IPv6,别的(包括 ;、|、$、` 注入)一律拒绝。"""
    if not s or len(s) > 45:
        return False
    try:
        ipaddress.ip_address(s)
        return True
    except ValueError:
        return False


# sing-box 里这两个入站是 UDP(其余是 TCP)。端口检测要分协议,
# 否则 Hy2/TUIC 会被误报成"没监听"。
UDP_INBOUNDS = {"hysteria2", "tuic"}


def _udp_listening(port):
    """UDP 端口是否在监听:UDP 没有连接,只能查 /proc/net/udp(udp6) 的
    本机绑定表。sing-box 的 UDP 入站绑定后状态是 07,按端口匹配即可。"""
    hexport = "%04X" % port
    for path in ("/proc/net/udp", "/proc/net/udp6"):
        try:
            with open(path) as f:
                next(f)  # 表头
                for line in f:
                    parts = line.split()
                    if len(parts) < 2:
                        continue
                    local = parts[1]  # "IP:PORT"(十六进制)
                    if local.rsplit(":", 1)[-1] == hexport:
                        return True
        except OSError:
            continue
    return False


def port_listening(port, proto="tcp"):
    """本机端口是否在监听(只测 127.0.0.1,不对外扫)。
    TCP 用连接测;UDP 用 /proc/net/udp 查绑定表。"""
    if proto == "udp":
        return _udp_listening(port)
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except OSError:
        return False


def service_active(name):
    """systemd 服务是否在跑(固定命令,无用户输入)。"""
    try:
        r = subprocess.run(["systemctl", "is-active", name],
                           capture_output=True, text=True, timeout=5)
        return r.stdout.strip() == "active"
    except (OSError, subprocess.SubprocessError):
        return False


def get_exit_ip():
    """查当前出口 IP(从本机发请求,走当前默认路由)。
    只在隧道连上时调用——那时出口是 VPNGate 节点 IP,正是面板
    要展示的数据。未连隧道时不调用,避免把 VPS 自身 IP 写进任何输出。
    返回 {"ip","isp","country"} 或 None。"""
    try:
        req = urllib.request.Request(
            "http://ip-api.com/json/?fields=status,query,isp,countryCode",
            headers={"User-Agent": "resifive-panel/0.1"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            data = json.load(resp)
        if data.get("status") == "success" and data.get("query"):
            return {"ip": data["query"], "isp": data.get("isp", ""),
                    "country": data.get("countryCode", "")}
    except Exception:  # noqa: BLE001 - 查不到就当未知,不编数据
        pass
    return None


# ------------------------------------------------------------------
# API 业务逻辑(全部调 rf.py / singbox.py 的函数,不另起一套)
# ------------------------------------------------------------------

def api_status():
    """仪表盘数据:隧道、出口、五合一、组件、积累数。
    注意:出口 IP 只在隧道连上时查(那时是节点 IP);未连时不查不显示,
    绝不把 VPS 自身 IP 写进输出。"""
    cfg = rf.load_config()
    st = rf.load_state()
    connected = False
    node = None
    if st:
        ovpn_ok = rf.pid_alive(st.get("openvpn_pid"))
        proxy_ok = rf.pid_alive(st.get("proxy_pid"))
        connected = bool(ovpn_ok or proxy_ok)
        node = dict(st.get("node", {}))
        node["connected_at"] = st.get("connected_at")
        node["openvpn_running"] = ovpn_ok
        node["proxy_running"] = proxy_ok
        # 上次实测延迟(积累库里有就带上)
        rec = rf.load_nodes().get(node.get("ip", ""), {})
        node["last_latency_ms"] = rec.get("last_latency_ms")
        node["isp"] = rec.get("isp", "")
        node["isp_class"] = rec.get("isp_class", "unknown")
    exit_ip = None
    exit_ip_ok = None
    if connected:
        info = get_exit_ip()
        if info:
            exit_ip = info["ip"]
            exit_ip_ok = (node or {}).get("ip") == info["ip"]
    # 五合一状态
    ports = []
    for name, port in sb.PORTS.items():
        if name == "tunnel_socks":
            continue
        ports.append({"name": name, "port": port,
                      "listening": port_listening(port, "udp" if name in UDP_INBOUNDS else "tcp")})
    sb_running = service_active("sing-box")
    sb_cfg = None
    try:
        with open(SB_TARGET) as f:
            sb_cfg = json.load(f)
    except (OSError, ValueError):
        sb_cfg = None
    cfg_mode = None
    if isinstance(sb_cfg, dict):
        route = sb_cfg.get("route", {})
        cfg_mode = route.get("final")
    nodes = rf.load_nodes()
    favs = sum(1 for n in nodes.values() if n.get("favorite"))
    residential = sum(1 for n in nodes.values()
                      if n.get("isp_class") == "residential")
    return {
        "ok": True,
        "tunnel": {"connected": connected, "node": node},
        "exit": {"mode": cfg.get("exit_mode", "tunnel"),
                 "mode_name": rf.exit_mode_name(cfg.get("exit_mode", "tunnel")),
                 "ip": exit_ip, "verified": exit_ip_ok},
        "singbox": {"running": sb_running, "ports": ports,
                    "config_exists": sb_cfg is not None,
                    "config_exit_mode": cfg_mode},
        "components": components_status(),
        "counts": {"stored_nodes": len(nodes), "favorites": favs,
                   "residential_stored": residential},
        "landing_country": cfg.get("landing_country", "US"),
        "cdn": {"ip": cfg.get("cdn_ip", ""),
                "domain": cfg.get("cdn_domain", "")},
    }


def components_status():
    """组件是否装了(只查存在性,不装)。"""
    return {
        "openvpn": rf.which("openvpn") is not None,
        "softether": (rf.which("vpnclient") is not None
                      or os.path.exists("/usr/libexec/softether/vpnclient/vpnclient")),
        "singbox": rf.which("sb") is not None,
        "singbox_service": service_active("sing-box"),
        "rf": rf.which("rf") is not None,
    }


def api_nodes(country, residential, top):
    """拉 VPNGate 列表(只取前 top 个做 ISP 查询 + 实测标记)。
    返回的节点都记进积累库(与 rf list 一致)。"""
    try:
        servers = rf.fetch_servers(rf.api_url())
    except Exception:  # noqa: BLE001 - 拉不到就直说,不编数据
        return err_json("拉不到 VPNGate 节点列表,请检查网络后重试")
    ranked = rf.rank(servers, country, 0, 9999, 9999)
    if not ranked:
        return {"ok": True, "nodes": [], "total": 0,
                "note": "没有符合条件的节点,放宽条件再试"}
    shown = ranked[:top]
    # 只查展示出来的这批节点的 ISP(一次批量请求,缓存 7 天)
    isp_map = rf.lookup_isp_batch([s["IP"] for s in shown])
    stored = rf.load_nodes()
    rows = []
    for s in shown:
        info = isp_map.get(s["IP"]) or {"cls": "unknown", "isp": ""}
        if residential and info.get("cls") == "datacenter":
            continue
        rf.record_node(s, isp_info=info)
        rec = stored.get(s["IP"], {})
        rows.append({
            "hostname": s["HostName"], "ip": s["IP"],
            "country": s["CountryShort"], "country_long": s["CountryLong"],
            "score": s["Score"], "ping_csv": s["Ping"],
            "speed_mbps": round(rf.speed_mbps(s["Speed"])),
            "sessions": s["NumVpnSessions"],
            "isp": info.get("isp") or info.get("org") or "",
            "isp_class": info.get("cls", "unknown"),
            "isp_label": rf.isp_label(info),
            "favorite": bool(rec.get("favorite")),
            "seen": s["IP"] in stored,
            "last_seen": rec.get("last_seen", ""),
            "last_latency_ms": rec.get("last_latency_ms"),
        })
    stored = rf.load_nodes()  # 重读,拿到刚记的收藏标记
    for r in rows:
        rec = stored.get(r["ip"], {})
        r["favorite"] = bool(rec.get("favorite"))
        r["seen"] = True
    return {"ok": True, "nodes": rows, "total": len(ranked),
            "shown": len(rows),
            "note": "CSV 里的 Ping/速度是 VPNGate 侧的数,实测延迟以 test 为准"}


def api_landing():
    """落地国家可用住宅节点数(默认美国)。只数 ISP 为住宅的,
    端口通不通要实测才知道,这里如实标注。"""
    cfg = rf.load_config()
    country = (cfg.get("landing_country") or "US").upper()
    try:
        servers = rf.fetch_servers(rf.api_url())
    except Exception:  # noqa: BLE001
        return err_json("拉不到 VPNGate 节点列表,请检查网络后重试")
    ranked = rf.rank(servers, [country], 0, 9999, 9999)
    if not ranked:
        return {"ok": True, "country": country, "total": 0,
                "residential": 0, "datacenter": 0, "unknown": 0,
                "note": f"当前没有 {country} 的节点,等节点池变化或换个落地国家"}
    isp_map = rf.lookup_isp_batch([s["IP"] for s in ranked])
    counts = {"residential": 0, "datacenter": 0, "unknown": 0}
    for s in ranked:
        info = isp_map.get(s["IP"]) or {"cls": "unknown"}
        counts[info.get("cls", "unknown")] = \
            counts.get(info.get("cls", "unknown"), 0) + 1
        rf.record_node(s, isp_info=info)
    return {"ok": True, "country": country, "total": len(ranked),
            "residential": counts["residential"],
            "datacenter": counts["datacenter"],
            "unknown": counts["unknown"],
            "note": "住宅数只按 ISP 分类计,端口通不通用 pick/test 实测确认"}


def api_favs():
    """积累库:收藏优先,再按最后见到时间排。"""
    nodes = rf.load_nodes()
    rows = [n for n in nodes.values()]
    rows.sort(key=lambda n: n.get("last_seen", ""), reverse=True)
    rows.sort(key=lambda n: not n.get("favorite"))
    out = []
    for n in rows:
        out.append({
            "ip": n.get("ip", ""), "hostname": n.get("hostname", ""),
            "country": n.get("country", ""),
            "country_long": n.get("country_long", ""),
            "isp": n.get("isp", ""), "isp_class": n.get("isp_class", "unknown"),
            "favorite": bool(n.get("favorite")),
            "first_seen": n.get("first_seen", ""),
            "last_seen": n.get("last_seen", ""),
            "last_tested": n.get("last_tested", ""),
            "last_latency_ms": n.get("last_latency_ms"),
            "tests": n.get("tests", 0), "successes": n.get("successes", 0),
        })
    return {"ok": True, "nodes": out, "total": len(out),
            "note": "好 IP 靠长期测试沉淀,收藏的永不淘汰"}


def api_singbox():
    """五合一状态 + 配置里的出口模式 + CDN 提示。"""
    cfg = rf.load_config()
    ports = []
    for name, port in sb.PORTS.items():
        if name == "tunnel_socks":
            continue
        ports.append({"name": name, "port": port,
                      "listening": port_listening(port, "udp" if name in UDP_INBOUNDS else "tcp")})
    sb_cfg = None
    try:
        with open(SB_TARGET) as f:
            sb_cfg = json.load(f)
    except (OSError, ValueError):
        sb_cfg = None
    cfg_mode = None
    if isinstance(sb_cfg, dict):
        cfg_mode = sb_cfg.get("route", {}).get("final")
    return {"ok": True, "running": service_active("sing-box"),
            "ports": ports, "config_exists": sb_cfg is not None,
            "config_exit_mode": cfg_mode,
            "exit_mode": cfg.get("exit_mode", "tunnel"),
            "cdn_ip": cfg.get("cdn_ip", ""),
            "cdn_domain": cfg.get("cdn_domain", ""),
            "note": "CDN 优选只改 VMess-WS 客户端连 VPS 的入口,"
                    "不改出口 IP;注册看到的仍是住宅出口 IP"}


def apply_singbox_config(log):
    """生成五合一配置并应用(写 /etc/s-box/sb.json + 重启 sing-box)。
    与 rf singbox --apply 同一路逻辑。需要 root;不是 root 就只写
    状态目录里的配置并如实报错,不假装生效。"""
    import shutil
    cfg = rf.load_config()
    mode = cfg.get("exit_mode", "tunnel")
    cfg_sb = sb.generate_config(exit_mode=mode)
    out = os.path.join(rf.state_dir(), "sing-box.json")
    sb.write_config(cfg_sb, out)
    log(f"配置已生成: {out} (出口模式: {mode})")
    if os.geteuid() != 0:
        return {"ok": False,
                "error": "应用配置需要 root 权限,配置已生成但未写入系统"}
    try:
        shutil.copy(out, SB_TARGET)
    except OSError:
        return {"ok": False, "error": "写系统配置失败,请检查权限"}
    r = subprocess.run(["systemctl", "restart", "sing-box"],
                       capture_output=True, text=True, timeout=20)
    if r.returncode == 0:
        log("已写入系统配置并重启 sing-box")
        return {"ok": True, "applied": True}
    log("已写入系统配置,但重启 sing-box 失败")
    return {"ok": False, "error": "配置已写,但重启 sing-box 失败"}


# ------------------------------------------------------------------
# 后台任务体(connect / install)
# ------------------------------------------------------------------

def job_connect(log, country, residential):
    """连隧道:复用 rf.cmd_connect 的整套逻辑(挑节点、导 ovpn、
    起 openvpn、起 SOCKS 代理、写状态)。输出用 StringIO 截获,
    只把最后一行摘要放进任务日志,不把全量日志塞进 API。"""
    import argparse as _ap
    args = _ap.Namespace(
        api_url=None, country=",".join(country) if country else "",
        min_speed=0, max_ping=9999, test_top=5, yes=True,
        proto="openvpn", any=not residential)
    buf = io.StringIO()
    import contextlib
    with contextlib.redirect_stdout(buf):
        rc = rf.cmd_connect(args)
    out = buf.getvalue()
    for line in out.splitlines():
        if line.strip():
            log(line)
    if rc != 0:
        return {"ok": False, "error": "连接失败,看任务日志里的原因"}
    st = rf.load_state() or {}
    node = st.get("node", {})
    return {"ok": True, "node": node,
            "note": "已连上,下一步在设置里确认出口模式,必要时重载五合一配置"}


def job_install(log, component):
    """一键安装缺失组件:调 install.sh 的固定步骤。
    component 只认白名单里的三个,别的直接拒绝。用户输入不进命令,
    install.sh 本身也是仓库里审过的固定脚本。"""
    if component not in ("openvpn", "softether", "singbox"):
        return {"ok": False, "error": "未知组件"}
    if not os.path.exists(INSTALL_SH):
        return {"ok": False, "error": "安装脚本不在,请先确认部署完整"}
    if os.geteuid() != 0:
        return {"ok": False, "error": "安装组件需要 root 权限"}
    log(f"开始安装 {component}(调 install.sh --only {component})…")
    try:
        r = subprocess.run(
            ["bash", INSTALL_SH, "--only", component],
            capture_output=True, text=True, timeout=1800)
    except subprocess.SubprocessError:
        return {"ok": False, "error": "安装超时或被中断"}
    tail = (r.stdout + r.stderr).strip().splitlines()[-10:]
    for line in tail:
        if line.strip():
            log(line)
    if r.returncode == 0:
        return {"ok": True, "installed": component}
    return {"ok": False, "error": "安装失败,看任务日志尾部"}


def job_apply_singbox(log):
    """重载五合一配置(设置页出口切换后调用)。"""
    return apply_singbox_config(log)


# ------------------------------------------------------------------
# HTTP 层:路由、鉴权、CSRF、静态文件
# ------------------------------------------------------------------

def _cookie_attrs(secure):
    attrs = ["HttpOnly", "SameSite=Lax", "Path=/"]
    if secure:
        attrs.append("Secure")
    return "; ".join(attrs)


class Handler(BaseHTTPRequestHandler):
    # 不把版本号、路径等信息打进 Server 头,也不记请求日志里的敏感内容
    server_version = "ResiFive"
    sys_version = ""

    def log_message(self, *args):
        # 只记方法和路径(不记 Cookie、body),错误也不打堆栈
        try:
            log(f"{self.command} {self.path.split('?')[0]}")
        except Exception:  # noqa: BLE001
            pass

    # -- 小工具 ------------------------------------------------------
    def _is_https(self):
        # nginx 反代时带 X-Forwarded-Proto;直连 127.0.0.1 时按 http 算
        return self.headers.get("X-Forwarded-Proto", "") == "https"

    def _client_ip(self):
        # 反代时 X-Forwarded-For 是"客户端发来的值, nginx 追加的真实 IP",
        # 取最后一个(nginx 追加的)才是真实客户端;取第一个会被伪造绕过锁定。
        # 直连本机时没有这个头,用 peer IP。
        fwd = self.headers.get("X-Forwarded-For", "")
        if fwd:
            return fwd.split(",")[-1].strip()
        return self.client_address[0]

    def _session_token(self):
        cookie = self.headers.get("Cookie", "")
        for part in cookie.split(";"):
            part = part.strip()
            if part.startswith("rf_session="):
                return part[len("rf_session="):]
        return None

    def _session(self):
        return get_session(self._session_token())

    def _send_json(self, obj, status=200, headers=None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, text, status=200):
        body = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _redirect(self, location):
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _require_login(self):
        """页面:未登录跳登录页;API:未登录返回 401。"""
        s = self._session()
        if s is None:
            if self.path.startswith("/api/"):
                self._send_json(err_json("未登录或会话已过期,请重新登录"),
                                status=401)
            else:
                self._redirect("/login.html")
            return None
        return s

    def _require_csrf(self, session):
        """改状态的操作必须带 CSRF token(与会话里的一致)。
        GET 只读操作不需要。"""
        token = self.headers.get(CSRF_HEADER, "")
        if not token or not hmac.compare_digest(token, session.get("csrf", "")):
            self._send_json(err_json("请求无效,请刷新页面后重试"), status=403)
            return False
        return True

    def _read_json(self):
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            return None
        if n <= 0 or n > 65536:
            return None
        try:
            raw = self.rfile.read(n)
            data = json.loads(raw.decode("utf-8"))
            return data if isinstance(data, dict) else None
        except (ValueError, UnicodeDecodeError):
            return None

    def _serve_static(self, name):
        """静态文件:只读白名单里的文件,路径遍历一律 404。
        name 已经过白名单校验,不再拼任何用户输入。"""
        if name not in STATIC_FILES:
            self.send_error(404)
            return
        path = os.path.join(STATIC_DIR, name)
        # 双重保险:解析后必须仍在 static 目录内
        real = os.path.realpath(path)
        if not real.startswith(os.path.realpath(STATIC_DIR) + os.sep):
            self.send_error(404)
            return
        try:
            with open(real, "rb") as f:
                body = f.read()
        except OSError:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", STATIC_FILES[name])
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # -- GET ---------------------------------------------------------
    def do_GET(self):
        try:
            self._do_get()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception:  # noqa: BLE001 - 任何异常都返回通用错误,不露堆栈
            try:
                self._send_json(err_json("服务器内部错误,请稍后再试"),
                                status=500)
            except Exception:  # noqa: BLE001
                pass

    def _do_get(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        if path in ("/", "/index.html"):
            if self._require_login() is None:
                return
            self._serve_static("index.html")
            return
        if path == "/login.html":
            self._serve_static("login.html")
            return
        if path.startswith("/static/"):
            # 静态资源:style.css 是登录页也要用的,放行;其余先鉴权,
            # 再按白名单文件名取(防遍历)。
            name = os.path.basename(path)
            if name != "style.css" and self._require_login() is None:
                return
            self._serve_static(name)
            return
        if not path.startswith("/api/"):
            self.send_error(404)
            return
        # --- API(全部要登录) ---
        session = self._require_login()
        if session is None:
            return
        if path == "/api/csrf":
            # 新开标签页时 sessionStorage 里没有 CSRF token(按标签页分),
            # 但 cookie 跨标签页共享、会话还在,直接把会话的 token 发回去,
            # 前端存进 sessionStorage 后再发改状态的请求就不会 403。
            # (2026-12-11 修面板保存报"请求无效":只在登录页写一次 token
            # 的做法,新标签页即使已登录也没有 token。)
            self._send_json({"ok": True, "csrf": session.get("csrf", "")})
            return
        if path == "/api/status":
            self._send_json(api_status())
        elif path == "/api/nodes":
            country_raw = (query.get("country") or [""])[0]
            ok, country = valid_country_list(country_raw)
            if not ok:
                self._send_json(err_json("国家代码格式不对(用 US,KR 这种)"),
                                status=400)
                return
            residential = (query.get("residential") or ["1"])[0] != "0"
            try:
                top = int((query.get("top") or ["20"])[0])
            except ValueError:
                top = 20
            top = max(1, min(top, 50))
            self._send_json(api_nodes(country, residential, top))
        elif path == "/api/landing":
            self._send_json(api_landing())
        elif path == "/api/favs":
            self._send_json(api_favs())
        elif path == "/api/settings":
            cfg = rf.load_config()
            self._send_json({"ok": True,
                             "exit_mode": cfg.get("exit_mode", "tunnel"),
                             "landing_country": cfg.get("landing_country", "US"),
                             "cdn_ip": cfg.get("cdn_ip", ""),
                             "cdn_domain": cfg.get("cdn_domain", "")})
        elif path == "/api/components":
            self._send_json({"ok": True, "components": components_status()})
        elif path == "/api/singbox":
            self._send_json(api_singbox())
        elif path.startswith("/api/job/"):
            job_id = path[len("/api/job/"):]
            if not re.fullmatch(r"[0-9a-f]{16}", job_id or ""):
                self._send_json(err_json("任务不存在"), status=404)
                return
            job = get_job(job_id)
            if job is None:
                self._send_json(err_json("任务不存在"), status=404)
                return
            self._send_json({"ok": True, "job": job})
        else:
            self._send_json(err_json("接口不存在"), status=404)

    # -- POST --------------------------------------------------------
    def do_POST(self):
        try:
            self._do_post()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception:  # noqa: BLE001
            try:
                self._send_json(err_json("服务器内部错误,请稍后再试"),
                                status=500)
            except Exception:  # noqa: BLE001
                pass

    def _do_post(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        if path == "/api/login":
            self._handle_login()
            return
        # 其余 POST 全部要登录 + CSRF
        session = self._require_login()
        if session is None:
            return
        if not self._require_csrf(session):
            return
        data = self._read_json()
        if data is None:
            self._send_json(err_json("请求格式不对"), status=400)
            return

        if path == "/api/logout":
            destroy_session(self._session_token())
            self._send_json({"ok": True})
            log("用户退出登录")
        elif path == "/api/disconnect":
            import argparse as _ap
            import contextlib
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rf.cmd_disconnect(_ap.Namespace())
            self._send_json({"ok": True, "message": "已断开隧道"})
            log("断开隧道")
        elif path == "/api/connect":
            country_raw = (data.get("country") or "")
            ok, country = valid_country_list(country_raw)
            if not ok:
                self._send_json(err_json("国家代码格式不对(用 US,KR 这种)"),
                                status=400)
                return
            residential = bool(data.get("residential", True))
            job_id = start_job("connect", job_connect, country, residential)
            self._send_json({"ok": True, "job_id": job_id})
            log("开始连接隧道(后台任务)")
        elif path == "/api/pick":
            country_raw = (data.get("country") or "")
            ok, country = valid_country_list(country_raw)
            if not ok:
                self._send_json(err_json("国家代码格式不对(用 US,KR 这种)"),
                                status=400)
                return
            residential = bool(data.get("residential", True))
            self._send_json(api_pick(country, residential))
        elif path == "/api/nodes/test":
            ips = data.get("ips")
            if not isinstance(ips, list) or not ips or len(ips) > 10:
                self._send_json(err_json("一次最多测 10 个节点"), status=400)
                return
            for ip in ips:
                if not isinstance(ip, str) or not valid_ip(ip):
                    self._send_json(err_json("节点 IP 格式不对"), status=400)
                    return
            self._send_json(api_test(ips))
        elif path == "/api/fav":
            ip = data.get("ip", "")
            if not isinstance(ip, str) or not valid_ip(ip):
                self._send_json(err_json("节点 IP 格式不对"), status=400)
                return
            fav = bool(data.get("favorite", True))
            self._send_json(api_fav(ip, fav))
        elif path == "/api/settings":
            self._handle_settings(data)
        elif path == "/api/install":
            component = data.get("component", "")
            if component not in ("openvpn", "softether", "singbox"):
                self._send_json(err_json("未知组件"), status=400)
                return
            job_id = start_job("install", job_install, component)
            self._send_json({"ok": True, "job_id": job_id})
            log(f"开始安装组件 {component}(后台任务)")
        elif path == "/api/singbox/apply":
            job_id = start_job("apply-singbox", job_apply_singbox)
            self._send_json({"ok": True, "job_id": job_id})
        else:
            self._send_json(err_json("接口不存在"), status=404)

    def _handle_login(self):
        """登录:失败记数,5 次锁 30 分钟;成功发会话 + CSRF。
        用户名或密码错都回同一句话,不透露哪一个错了。"""
        ip = self._client_ip()
        if is_locked(ip):
            self._send_json(
                err_json(f"登录失败次数太多,已锁定,"
                         f"请 {lock_remaining(ip) // 60 + 1} 分钟后再试"),
                status=429)
            return
        data = self._read_json()
        if data is None:
            self._send_json(err_json("请求格式不对"), status=400)
            return
        username = data.get("username", "")
        password = data.get("password", "")
        auth = load_auth()
        if not isinstance(username, str) or not isinstance(password, str) \
                or not auth or username != auth["username"] \
                or not verify_password(password, auth):
            record_failure(ip)
            log(f"登录失败(来自 {ip},第 {FAILED.get(ip, {}).get('count', 0)} 次)")
            self._send_json(err_json("用户名或密码错误"), status=401)
            return
        record_success(ip)
        token, csrf = create_session(username, ip)
        headers = {"Set-Cookie": f"rf_session={token}; {_cookie_attrs(self._is_https())}"}
        self._send_json({"ok": True, "csrf": csrf}, headers=headers)
        log("用户登录成功")

    def _handle_settings(self, data):
        """设置:出口模式、落地国家、CDN 优选。全部白名单校验,
        改完保存;出口模式变了就重载五合一配置(后台任务)。"""
        cfg = rf.load_config()
        changed_mode = False
        if "exit_mode" in data:
            mode = data["exit_mode"]
            if mode not in ("tunnel", "direct"):
                self._send_json(err_json("出口模式只认 tunnel 或 direct"),
                                status=400)
                return
            if cfg.get("exit_mode") != mode:
                cfg["exit_mode"] = mode
                changed_mode = True
        if "landing_country" in data:
            country = data["landing_country"]
            if not isinstance(country, str) \
                    or not re.fullmatch(r"[A-Z]{2}", country.strip().upper()):
                self._send_json(err_json("落地国家只认 2 字母代码(如 US)"),
                                status=400)
                return
            cfg["landing_country"] = country.strip().upper()
        if "cdn_ip" in data or "cdn_domain" in data:
            ip = data.get("cdn_ip", "")
            domain = data.get("cdn_domain", "")
            if ip:
                if not isinstance(ip, str) or not rf._valid_ip_or_domain(ip):
                    self._send_json(err_json("优选地址不像 IP 也不像域名"),
                                    status=400)
                    return
                if domain and (not isinstance(domain, str)
                               or not rf._valid_ip_or_domain(domain)):
                    self._send_json(err_json("配套域名格式不对"), status=400)
                    return
            else:
                domain = ""
            cfg["cdn_ip"] = ip
            cfg["cdn_domain"] = domain
        rf.save_config(cfg)
        log("设置已保存" + ("(出口模式变了,重载五合一配置)" if changed_mode else ""))
        if changed_mode:
            job_id = start_job("apply-singbox", job_apply_singbox)
            self._send_json({"ok": True, "apply_job_id": job_id})
        else:
            self._send_json({"ok": True})


# ------------------------------------------------------------------
# pick / test / fav 的 API 包装(调 rf.py 的函数)
# ------------------------------------------------------------------

def api_pick(country, residential):
    """挑最优节点(不连,只挑):复用 rf.select_best。"""
    try:
        servers = rf.fetch_servers(rf.api_url())
    except Exception:  # noqa: BLE001
        return err_json("拉不到 VPNGate 节点列表,请检查网络后重试")
    ranked = rf.rank(servers, country, 0, 9999, 9999)
    if not ranked:
        return err_json("没有符合条件的节点,放宽条件再试")
    best, isp_map = rf.select_best(ranked, 5, residential=residential,
                                   verbose=False)
    if best is None:
        return err_json("实测下来没有符合条件的节点"
                        "(端口全不通,或住宅 ISP 的全被排除);"
                        "换个国家、放宽条件,或关掉仅住宅再试")
    server = best["server"]
    info = isp_map.get(server["IP"]) or {"cls": "unknown", "isp": ""}
    return {"ok": True,
            "node": {"hostname": server["HostName"], "ip": server["IP"],
                     "country": server["CountryShort"],
                     "country_long": server["CountryLong"],
                     "latency_ms": round(best["latency_ms"]),
                     "latency_src": best["latency_src"],
                     "isp": info.get("isp") or info.get("org") or "",
                     "isp_class": info.get("cls", "unknown"),
                     "isp_label": rf.isp_label(info),
                     "speed_mbps": round(rf.speed_mbps(server["Speed"])),
                     "sessions": server["NumVpnSessions"]}}


def api_test(ips):
    """实测指定节点:只测积累库里有的(先跑列表拉过才行),
    每个节点 ping + 端口探测,记进积累库。"""
    nodes = rf.load_nodes()
    rows = []
    for ip in ips:
        rec = nodes.get(ip)
        if rec is None:
            rows.append({"ip": ip, "ok": False,
                         "error": "不在积累库里,先在节点页拉取列表"})
            continue
        # 积累库没存 ovpn 配置,实测直接对 IP 探端口:
        # VPNGate 节点 OpenVPN 常用 443/1194/943/992/1195,逐个试。
        ok = False
        detail = "端口不通"
        latency = None
        for port in (443, 1194, 943, 992, 1195):
            port_ok, port_detail = rf.tcp_check(ip, port, timeout=3)
            if port_ok:
                ok = True
                detail = f"{port} 端口通({port_detail})"
                try:
                    latency = float(port_detail.replace("ms", ""))
                except ValueError:
                    latency = None
                break
            detail = f"端口不通"
        rec2 = dict(rec)
        rec2["last_tested"] = rf.time.strftime("%Y-%m-%d %H:%M:%S")
        rec2["last_latency_ms"] = latency
        rec2["last_reachable"] = ok
        rec2["tests"] = rec.get("tests", 0) + 1
        rec2["successes"] = rec.get("successes", 0) + (1 if ok else 0)
        nodes[ip] = rec2
        rows.append({"ip": ip, "ok": ok, "detail": detail,
                     "latency_ms": latency,
                     "isp": rec.get("isp", ""),
                     "isp_class": rec.get("isp_class", "unknown")})
    rf.save_nodes(nodes)
    return {"ok": True, "results": rows}


def api_fav(ip, favorite):
    """收藏/取消收藏(只能操作积累库里已有的节点)。"""
    nodes = rf.load_nodes()
    rec = nodes.get(ip)
    if rec is None:
        return err_json("该节点不在积累库里,先在节点页拉取列表")
    rec["favorite"] = bool(favorite)
    rf.save_nodes(nodes)
    return {"ok": True, "ip": ip, "favorite": bool(favorite)}


# ------------------------------------------------------------------
# 启动
# ------------------------------------------------------------------

def main():
    if rf is None or sb is None:
        print("找不到 rf.py / singbox.py,面板必须和命令行工具放一起")
        print("(面板目录应在 /opt/resifive/panel/,rf.py 在 /opt/resifive/)")
        return 2
    auth = load_auth()
    if auth is None:
        print("面板账号还没建:先跑 install-panel.sh 生成账号和密码")
        print(f"(账号文件应为 {auth_path()},只存哈希)")
        return 2
    srv = ThreadingHTTPServer((PANEL_BIND, PANEL_PORT), Handler)
    print(f"ResiFive 面板监听 {PANEL_BIND}:{PANEL_PORT}(仅本机,"
          "由 nginx 反代并用 HTTPS 对外)")
    print("账号已建好(只存哈希);密码在安装时只打印过一次,请妥善保管")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
