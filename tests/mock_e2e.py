#!/usr/bin/env python3
"""ResiFive v0.2 mock 端到端测试:本地 HTTP 服务同时模拟
VPNGate 接口和 ip-api.com 批量接口,全程不联网。
用法: python3 mock_e2e.py  (跑完自动停,打印每一步结果)"""
import base64
import json
import os
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

OVPN = ("client\ndev tun\nproto tcp\nremote 127.0.0.1 11999\n"
        "resolv-retry infinite\nnobind\npersist-key\npersist-tun\nverb 3\n")

# 三个 mock 节点:一个住宅(KR Kornet)、一个机房(SoftEther)、一个住宅(US)
# Score 顺序故意让机房节点排第一,验证 pick 默认会排除它。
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
                   "isp": "SoftEther", "org": "SoftEther",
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


class H(BaseHTTPRequestHandler):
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
        if self.path == "/batch":
            n = int(self.headers.get("Content-Length", 0))
            reqs = json.loads(self.rfile.read(n))
            # 注意:真实 ip-api 批量接口返回的行不带 query 字段(除非
            # fields 里写了 query),行顺序与请求顺序一致;这里故意
            # 不回 query,逼代码走位置兜底,跟真接口行为一致。
            out = []
            for r in reqs:
                row = dict(ISP.get(r["query"], {"query": r["query"],
                                                "status": "fail"}))
                row.pop("query", None)
                out.append(row)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(out).encode())
        else:
            self.send_response(404)
            self.end_headers()


def main():
    # 假的 OpenVPN 端口:三个 mock 节点的 ovpn 都指 127.0.0.1:11999,
    # 这里起个监听让 TCP 端口探测通过(只 accept 就关,不做协议)。
    lst = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    lst.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    lst.bind(("127.0.0.1", 11999))
    lst.listen(5)

    def accept_loop():
        while True:
            try:
                c, _ = lst.accept()
                c.close()
            except OSError:
                return

    threading.Thread(target=accept_loop, daemon=True).start()
    srv = HTTPServer(("127.0.0.1", 0), H)
    port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    env = dict(os.environ)
    env["RF_API_URL"] = f"http://127.0.0.1:{port}/api/iphone/"
    env["RF_ISP_API_URL"] = f"http://127.0.0.1:{port}/batch"
    env["RF_STATE_DIR"] = "/tmp/rf-mock-state"
    subprocess.run(["rm", "-rf", "/tmp/rf-mock-state"])
    rf = os.environ.get("RF_PY") or os.path.join(
        os.path.expanduser("~"), "workspace", "projects", "resifive", "rf.py")

    def run(*args, expect=0):
        r = subprocess.run([sys.executable, rf, *args], env=env,
                           capture_output=True, text=True, timeout=60)
        print(f"$ rf {' '.join(args)} (exit {r.returncode})")
        print(r.stdout.rstrip())
        if r.stderr.strip():
            print("STDERR:", r.stderr.strip())
        assert r.returncode == expect, f"期望 exit {expect},实际 {r.returncode}"
        return r.stdout

    # 1. list:三节点都出现,机房节点排第一(Score 最高)
    out = run("list", "--top", "3")
    assert "10.0.0.201" in out and "10.0.0.202" in out and "10.0.0.203" in out
    # 2. list --saved:刚积累的三个节点都在
    out = run("list", "--saved")
    assert "10.0.0.201" in out and "10.0.0.202" in out
    # 3. test:测前 2 个,ISP 分类应显示(机房/住宅)
    out = run("test", "--top", "2")
    assert "机房(SoftEther)" in out, "test 应显示机房 ISP"
    assert "住宅(Korea Telecom)" in out, "test 应显示住宅 ISP"
    # 4. pick 默认(住宅):机房节点延迟再低也应被排除,选住宅节点
    out = run("pick", "--test-top", "3", "--out", "/tmp/rf-mock.ovpn")
    best_line = [ln for ln in out.splitlines() if ln.startswith("最优:")]
    assert len(best_line) == 1, "应有一行最优输出"
    assert "10.0.0.202" in best_line[0] or "10.0.0.203" in best_line[0], \
        f"住宅模式应选住宅节点(.202/.203),实际: {best_line[0]}"
    assert "10.0.0.201" not in best_line[0], "机房节点(.201)不能被选中"
    assert "机房(SoftEther),跳过" in out, "应打印跳过机房节点的原因"
    # 5. pick --any:选延迟最低的(这里三个都是 127.0.0.1 回环,延迟相近;
    #    只验证能跑通且选了某个节点)
    out = run("pick", "--test-top", "3", "--any", "--out", "/tmp/rf-mock-any.ovpn")
    assert "最优" in out
    # 6. fav / favs / unfav
    out = run("fav", "10.0.0.202")
    assert "已收藏" in out
    out = run("favs")
    assert "★" in out and "10.0.0.202" in out
    out = run("list", "--top", "3")
    assert "★" in out, "list 应标出收藏节点"
    out = run("unfav", "10.0.0.202")
    assert "已取消收藏" in out
    # 7. fav 不在库里的 IP 应失败
    run("fav", "8.8.8.8", expect=1)
    print("MOCK E2E 全部通过: list/test/pick(住宅过滤)/pick --any/fav/favs/unfav")
    srv.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
