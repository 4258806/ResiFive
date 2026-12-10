#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""test_panel.py - ResiFive 面板沙箱测试(功能 + 安全)。
用法: python3 test_panel.py
启动一个本地 mock VPNGate + mock ip-api 服务,再起面板服务器
(临时状态目录 + 临时账号),逐项测功能与安全,打印 PASS/FAIL 表。

安全测试覆盖:
  1. 未登录不能访问任何页面与 API(逐个接口);
  2. 错密码 5 次锁定(测试用短锁定时长,验证锁定与解锁);
  3. 会话超时(测试用短超时);
  4. 退出后会话失效;
  5. 恶意输入(127.0.0.1;id、../、<script>)被拒绝/转义,不执行;
  6. 改状态操作无 CSRF token 被拒绝;
  7. 返回里不含敏感信息(密码、token、私钥、VPS IP、内部路径、堆栈)。
"""
import base64
import http.client
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

# 测试密码随机生成(只存在临时账号文件里,跑完就删,不写进仓库);
# 泄露检查的敏感 IP 从环境变量来,不写进文件,避免把真实 IP 推上 GitHub。
TEST_PASSWORD = secrets.token_urlsafe(12)
CANARY_IPS = [s for s in
              os.environ.get("RF_TEST_CANARY", "").split(",") if s]

HERE = os.path.dirname(os.path.abspath(__file__))
PARENT = os.path.dirname(HERE)
sys.path.insert(0, PARENT)
sys.path.insert(0, HERE)

import panel as panel_mod  # noqa: E402

# ---------- mock VPNGate + ip-api ----------
OVPN = ("client\ndev tun\nproto tcp\nremote 127.0.0.1 11999\n"
        "resolv-retry infinite\nnobind\npersist-key\npersist-tun\nverb 3\n")
ROWS = [
    ("public-vpn-201", "10.0.0.201", 3000000, 20, 300000000, "Japan", "JP"),
    ("public-vpn-202", "10.0.0.202", 2900000, 15, 250000000, "Korea", "KR"),
    ("public-vpn-203", "10.0.0.203", 2800000, 25, 200000000, "United States", "US"),
]
CSV = ("*vpn_servers\n\n#HostName,IP,Score,Ping,Speed,CountryLong,"
       "CountryShort,NumVpnSessions,Uptime,TotalUsers,TotalTraffic,"
       "LogType,Operator,Message,OpenVPN_ConfigData_Base64\n\n")
for h, ip, score, ping, speed, cl, cs in ROWS:
    CSV += (f"{h},{ip},{score},{ping},{speed},{cl},{cs},50,1000000,"
            f"1000,1000000,2weeks,Test Operator,,"
            + base64.b64encode(OVPN.encode()).decode() + "\n")

ISP = {
    "10.0.0.201": {"query": "10.0.0.201", "status": "success",
                   "isp": "<script>alert(1)</script>", "org": "SoftEther",
                   "as": "AS36599 SoftEther", "asname": "SE",
                   "countryCode": "JP"},
    "10.0.0.202": {"query": "10.0.0.202", "status": "success",
                   "isp": "Korea Telecom", "org": "Kornet",
                   "as": "AS9318 Kornet", "asname": "KORNET",
                   "countryCode": "KR"},
    "10.0.0.203": {"query": "10.0.0.203", "status": "success",
                   "isp": "Comcast Cable Communications, LLC",
                   "org": "Comcast", "as": "AS7922 Comcast",
                   "asname": "COMCAST-7922", "countryCode": "US"},
}


class MockHandler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path == "/api/iphone/":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(CSV.encode())
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b"[]"
        try:
            ips = json.loads(body.decode())
        except ValueError:
            ips = []
        out = []
        if isinstance(ips, list):
            for item in ips:
                q = item.get("query") if isinstance(item, dict) else item
                row = ISP.get(q)
                if row:
                    out.append(row)
                else:
                    out.append({"query": q, "status": "fail",
                                "message": "private range"})
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(out).encode())


# ---------- 测试框架 ----------
RESULTS = []


def check(name, ok, detail=""):
    RESULTS.append((name, bool(ok), detail))
    print(f"[{'PASS' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))


class Client:
    """最小 HTTP 客户端(带 cookie)。"""

    def __init__(self, port):
        self.port = port
        self.cookie = ""

    def req(self, method, path, body=None, headers=None, use_cookie=True):
        h = dict(headers or {})
        if use_cookie and self.cookie:
            h["Cookie"] = self.cookie
        data = json.dumps(body).encode() if body is not None else None
        if data is not None:
            h["Content-Type"] = "application/json"
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        conn.request(method, path, body=data, headers=h)
        r = conn.getresponse()
        raw = r.read()
        conn.close()
        sc = r.getheader("Set-Cookie", "")
        if "rf_session=" in sc:
            self.cookie = sc.split(";")[0]
        try:
            parsed = json.loads(raw.decode())
        except ValueError:
            parsed = None
        return r.status, dict(r.getheaders()), raw, parsed


def main():
    tmp = tempfile.mkdtemp(prefix="resifive-panel-test-")
    state = os.path.join(tmp, "state")
    os.makedirs(state, exist_ok=True)
    os.environ["RF_STATE_DIR"] = state
    # 注意:panel.py 在 import 时读了 RF_SESSION_SECONDS/RF_LOCKOUT_SECONDS,
    # 测试脚本 import 在 main() 之前,所以这里直接改模块属性(运行时查表,有效)。
    panel_mod.SESSION_TIMEOUT = 3     # 测试用短会话超时
    panel_mod.LOCKOUT_SECONDS = 3     # 测试用短锁定
    # mock 服务
    mock = HTTPServer(("127.0.0.1", 0), MockHandler)
    mock_port = mock.server_address[1]
    threading.Thread(target=mock.serve_forever, daemon=True).start()
    os.environ["RF_API_URL"] = f"http://127.0.0.1:{mock_port}/api/iphone/"
    os.environ["RF_ISP_API_URL"] = f"http://127.0.0.1:{mock_port}/batch"
    # 面板账号(测试密码,只存在内存与临时文件)
    panel_mod.save_auth("admin", TEST_PASSWORD)
    # 面板服务器(临时端口)
    srv = panel_mod.ThreadingHTTPServer(("127.0.0.1", 0),
                                        panel_mod.Handler)
    port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    print(f"mock 端口 {mock_port},面板端口 {port},状态目录 {state}")
    time.sleep(0.3)

    c = Client(port)
    anon = Client(port)

    # ---- 1. 未登录不能访问 ----
    for p in ["/", "/index.html", "/api/status", "/api/nodes",
              "/api/favs", "/api/settings", "/api/components",
              "/api/singbox", "/api/landing"]:
        st, _, _, _ = anon.req("GET", p, use_cookie=False)
        check(f"未登录 GET {p} 被拒绝", st in (302, 401), f"状态 {st}")
    st, _, _, _ = anon.req("POST", "/api/disconnect", body={})
    check("未登录 POST /api/disconnect 被拒绝", st == 401, f"状态 {st}")
    st, _, _, _ = anon.req("POST", "/api/connect", body={})
    check("未登录 POST /api/connect 被拒绝", st == 401, f"状态 {st}")
    st, _, _, _ = anon.req("POST", "/api/settings", body={})
    check("未登录 POST /api/settings 被拒绝", st == 401, f"状态 {st}")
    st, _, raw, _ = anon.req("GET", "/login.html", use_cookie=False)
    check("登录页可直接打开", st == 200 and b"ResiFive" in raw, f"状态 {st}")

    # ---- 2. 登录 ----
    st, _, _, d = c.req("POST", "/api/login",
                        body={"username": "admin", "password": "wrong"})
    check("错密码登录失败", st == 401 and d and not d.get("ok"), f"状态 {st}")
    st, _, _, d = c.req("POST", "/api/login",
                        body={"username": "admin", "password": TEST_PASSWORD})
    csrf = (d or {}).get("csrf", "")
    check("正确密码登录成功", st == 200 and d and d.get("ok") and csrf,
          f"状态 {st}")
    c2 = Client(port)
    c2.cookie = c.cookie
    c2_csrf = csrf

    # ---- 3. 登录后 API 正常 ----
    st, _, _, d = c2.req("GET", "/api/status")
    check("登录后 /api/status 正常",
          st == 200 and d and d.get("ok"), f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/nodes?country=&residential=1&top=20")
    n = (d or {}).get("nodes", [])
    check("登录后 /api/nodes 返回 mock 节点(机房被排除)",
          st == 200 and d and d.get("ok") and len(n) == 2,
          f"状态 {st},节点数 {len(n)}")
    # XSS:mock 里 10.0.0.201 的 ISP 是 <script>,它被排除在住宅列表外;
    # 改查全部,确认 JSON 里原样返回(由前端 textContent 转义,不是 HTML)。
    st, _, _, d = c2.req("GET", "/api/nodes?country=&residential=0&top=20")
    raw_isp = ""
    for row in (d or {}).get("nodes", []):
        if row["ip"] == "10.0.0.201":
            raw_isp = row["isp_label"]
    check("ISP 含 <script> 时 API 只做 JSON 编码(不拼 HTML)",
          "<script>alert(1)</script>" in raw_isp, f"isp_label={raw_isp!r}")
    st, _, _, d = c2.req("GET", "/api/favs")
    check("登录后 /api/favs 正常", st == 200 and d and d.get("ok"),
          f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/settings")
    check("登录后 /api/settings 正常",
          st == 200 and d and d.get("ok")
          and d.get("landing_country") == "US", f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/components")
    check("登录后 /api/components 正常", st == 200 and d and d.get("ok"),
          f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/landing")
    check("登录后 /api/landing 返回美国计数",
          st == 200 and d and d.get("ok") and d.get("country") == "US",
          f"状态 {st}")

    # ---- 4. CSRF ----
    st, _, _, d = c2.req("POST", "/api/disconnect", body={})
    check("无 CSRF token 的改状态操作被拒绝",
          st == 403, f"状态 {st}")
    st, _, _, d = c2.req("POST", "/api/disconnect", body={},
                         headers={"X-CSRF-Token": c2_csrf})
    check("带正确 CSRF token 的断开操作放行",
          st == 200 and d and d.get("ok"), f"状态 {st}")

    # ---- 5. 恶意输入 ----
    st, _, _, d = c2.req("POST", "/api/fav",
                         body={"ip": "127.0.0.1;id", "favorite": True},
                         headers={"X-CSRF-Token": c2_csrf})
    check("收藏恶意 IP(127.0.0.1;id)被拒绝", st == 400, f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/nodes?country=US;id&top=5")
    check("国家参数注入(US;id)被拒绝", st == 400, f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/nodes?country=<script>&top=5")
    check("国家参数 XSS(<script>)被拒绝", st == 400, f"状态 {st}")
    st, _, _, d = c2.req("POST", "/api/settings",
                         body={"cdn_ip": "<script>alert(1)</script>"},
                         headers={"X-CSRF-Token": c2_csrf})
    check("CDN 地址 XSS 被拒绝", st == 400, f"状态 {st}")
    st, _, _, d = c2.req("POST", "/api/settings",
                         body={"cdn_ip": "1.2.3.4; rm -rf /"},
                         headers={"X-CSRF-Token": c2_csrf})
    check("CDN 地址命令注入被拒绝", st == 400, f"状态 {st}")
    st, _, _, d = c2.req("GET", "/static/../panel.py")
    check("路径遍历(/static/../panel.py)被拒绝",
          st in (302, 404), f"状态 {st}")
    st, _, _, d = c2.req("GET", "/static/panel.py")
    check("静态白名单外文件(panel.py)不提供",
          st in (302, 404), f"状态 {st}")
    st, _, _, d = c2.req("GET", "/api/job/../../etc/passwd")
    check("任务 id 遍历被拒绝", st == 404, f"状态 {st}")
    st, _, _, d = c2.req("POST", "/api/install",
                         body={"component": "openvpn;id"},
                         headers={"X-CSRF-Token": c2_csrf})
    check("安装组件名注入被拒绝", st == 400, f"状态 {st}")

    # ---- 6. 敏感信息不泄露 ----
    # 通用标记(密码/token/私钥/堆栈/内部路径)常查;真实 IP 的金丝雀
    # 从环境变量 RF_TEST_CANARY 来(不写进文件,避免把真实 IP 推上 GitHub)。
    st, _, raw, d = c2.req("GET", "/api/status")
    text = raw.decode("utf-8", "replace")
    bad = [t for t in [TEST_PASSWORD, "token", "PRIVATE KEY", "Traceback",
                       "/root/", "/home/"] + CANARY_IPS
           if t in text]
    check("状态接口不含密码/token/私钥/真实 IP/内部路径/堆栈",
          not bad, f"命中: {bad}" if bad else "")
    st, _, raw, d = c2.req("GET", "/api/nodes?country=&residential=0&top=20")
    text = raw.decode("utf-8", "replace")
    bad = [t for t in [TEST_PASSWORD, "PRIVATE KEY", "Traceback"]
           + CANARY_IPS if t in text]
    check("节点接口不含敏感信息", not bad, f"命中: {bad}" if bad else "")

    # ---- 7. 暴力登录锁定 ----
    c3 = Client(port)
    for _ in range(5):
        c3.req("POST", "/api/login",
               body={"username": "admin", "password": "wrong"})
    st, _, _, d = c3.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD})
    check("连续 5 次错密码后锁定(正确密码也进不去)",
          st == 429, f"状态 {st}")
    time.sleep(3.5)  # 测试用短锁 3 秒,等它过期
    st, _, _, d = c3.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD})
    check("锁定过期后正确密码能登录",
          st == 200 and d and d.get("ok"), f"状态 {st}")

    # ---- 7b. 反代场景:nginx 会把真实 IP 追加到 X-Forwarded-For 最后,
    # 面板取最后一个做锁定键。攻击者伪造第一个值也绕不过锁定。
    c4 = Client(port)
    xff_spoof = {"X-Forwarded-For": "9.9.9.9, 127.0.0.1"}
    for _ in range(5):
        c4.req("POST", "/api/login",
               body={"username": "admin", "password": "wrong"},
               headers=xff_spoof)
    st, _, _, d = c4.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD},
                         headers={"X-Forwarded-For": "8.8.8.8, 127.0.0.1"})
    check("伪造 XFF 第一跳也绕不过锁定(键是 nginx 追加的真实 IP)",
          st == 429, f"状态 {st}")
    time.sleep(3.5)
    st, _, _, d = c4.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD},
                         headers={"X-Forwarded-For": "8.8.8.8, 127.0.0.1"})
    check("反代场景锁定过期后能登录",
          st == 200 and d and d.get("ok"), f"状态 {st}")

    # ---- 8. 会话超时 ----
    time.sleep(3.5)  # 测试用短会话 3 秒
    st, _, _, d = c2.req("GET", "/api/status")
    check("会话超时后旧 cookie 失效", st == 401, f"状态 {st}")

    # ---- 9. 退出后失效 ----
    st, _, _, d = c3.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD})
    csrf3 = (d or {}).get("csrf", "")
    c3h = {"X-CSRF-Token": csrf3}
    st, _, _, d = c3.req("POST", "/api/logout", body={}, headers=c3h)
    check("退出登录成功", st == 200 and d and d.get("ok"), f"状态 {st}")
    st, _, _, d = c3.req("GET", "/api/status")
    check("退出后会话失效", st == 401, f"状态 {st}")

    # ---- 10. 收藏/设置正常流程 ----
    st, _, _, d = c3.req("POST", "/api/login",
                         body={"username": "admin", "password": TEST_PASSWORD})
    csrf4 = (d or {}).get("csrf", "")
    h4 = {"X-CSRF-Token": csrf4}
    st, _, _, d = c3.req("POST", "/api/fav",
                         body={"ip": "10.0.0.202", "favorite": True},
                         headers=h4)
    check("收藏积累库里的节点成功",
          st == 200 and d and d.get("ok"), f"状态 {st}")
    st, _, _, d = c3.req("GET", "/api/favs")
    favs = [n for n in (d or {}).get("nodes", [])
            if n["ip"] == "10.0.0.202" and n["favorite"]]
    check("收藏后在积累列表里标 ★", len(favs) == 1, f"状态 {st}")
    st, _, _, d = c3.req("POST", "/api/settings",
                         body={"landing_country": "KR"},
                         headers=h4)
    check("设置落地国家成功", st == 200 and d and d.get("ok"), f"状态 {st}")
    st, _, _, d = c3.req("GET", "/api/settings")
    check("落地国家已存为 KR",
          d and d.get("landing_country") == "KR", f"状态 {st}")

    srv.shutdown()
    mock.shutdown()
    shutil.rmtree(tmp, ignore_errors=True)
    print()
    failed = [r for r in RESULTS if not r[1]]
    print(f"共 {len(RESULTS)} 项,通过 {len(RESULTS) - len(failed)} 项,"
          f"失败 {len(failed)} 项")
    if failed:
        for name, _, detail in failed:
            print(f"  FAIL: {name} {detail}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
