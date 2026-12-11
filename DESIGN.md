# ResiFive 设计文档 (v0.2.1)

## 目标

一个工具同时解决两件事：VPNGate 免费住宅 IP 节点管理 + sing-box 五合一协议。
命令行先行，跑通再加面板。代码只用 Python 标准库，透明可读，不是个黑盒子。

## 两层结构

```
客户端(v2rayN / Throne / sing-box)
   │  VLESS / VMess / Hy2 / TUIC / AnyTLS
   ▼
┌──────────────────────────────┐
│ 上层:sing-box 五合一          │  rf singbox 生成配置
│ 5 个入站,出站统一走 SOCKS5    │  /etc/s-box/sb.json
└──────────────┬───────────────┘
               │ SOCKS5 127.0.0.1:11801
               ▼
┌──────────────────────────────┐
│ 下层:VPNGate 隧道管理         │  rf connect/status/disconnect
│ 拉节点 -> 实测 -> 连 OpenVPN   │  openvpn + 隧道 SOCKS5 代理
│ 策略路由:只有代理走 tun0,管理  │  v0.2.1:主默认路由不动,
│ 流量走主路由,出口是节点 IP     │  隧道不再切默认路由
└──────────────┬───────────────┘
               │ OpenVPN 隧道
               ▼
         VPNGate 节点(住宅 IP)
```

- 下层只管隧道：节点从 VPNGate 公开接口拉，实测后挑最快的连，断了重选。
- 上层只管协议：5 个入站互不干扰，出站全部指向下层的隧道代理。
- 两层之间只有一个耦合点：隧道 SOCKS5 代理的地址 `127.0.0.1:11801`。

## 节点来源

- VPNGate 公开接口 `https://www.vpngate.net/api/iphone/`，返回 CSV。
  每行最后一个字段是该节点的完整 OpenVPN 配置（base64，自带 CA 证书），
  无需账号。CSV 的 Ping/Speed 是 VPNGate 侧测的，只做初筛。
- 全球库的 SSL-VPN 节点不在这个接口里，要走 SoftEther 客户端，
  那是 v0.3 的事。v0.2 只做 OpenVPN，不假装支持 SSL-VPN。
- 节点随时上下线，住宅 IP 随时会变：列表是快照，必须重拉重测，
  不能写死一个节点。

## 冻结端口规则

端口常量只在 `singbox.py` 的 `PORTS` 里定义一处，`rf.py` 从那里 import，
其它地方一律不硬编码。定稿之后版本之间永不改动。

背景：AimiliVPN 曾经把代理从 8500 改成 1081，结果九合一里走 VPNGate
的那根线（指到 8500）直接断了。ResiFive 不重蹈覆辙：改端口宁可大版本
号升级加明确通告，也不悄悄换。

| 用途 | 端口 |
| --- | --- |
| 隧道 SOCKS5 代理（只监听本机） | 11801 |
| VLESS Reality | 14443 |
| VMess WS | 14444 |
| Hysteria2 | 14445 |
| TUIC | 14446 |
| AnyTLS | 14447 |

## 跨系统支持

Debian 13 与 Ubuntu 22.04/24.04 都支持，安装脚本先读 `/etc/os-release`
判系统再分路装。两个系统都用 apt，sing-box 是静态二进制，OpenVPN 和
Python 两边都有。唯一的区别是 SoftEther：Ubuntu 仓库有 `softether-vpnclient`
直接 apt 装；Debian 仓库没有，从官网源码编译装到
`/usr/libexec/softether/vpnclient/`，配 systemd 服务。

## 状态文件

默认 `~/.local/share/resifive/`（环境变量 `RF_STATE_DIR` 可改）：

- `state.json`：当前节点、openvpn PID、代理 PID、连上时间（600 权限）。
- `config.json`：用户设置（600 权限），与连接状态分开存：
  `exit_mode`（tunnel 住宅 IP / direct VPS 直连）、`cdn_ip` / `cdn_domain`
  （CDN 优选，VMess-WS 专用，可选）。
- `node.ovpn`：当前节点的 OpenVPN 配置。
- `vpn-auth.txt`：VPNGate 默认凭证 vpn/vpn（600 权限，配置要求时才生成）。
- `credentials.json`：五合一的 UUID/密码/Reality 私钥（600 权限，生成后复用）。
- `selfsigned.crt/.key`：Hy2/TUIC/AnyTLS 的自签证书。
- `sing-box.json`：生成的五合一配置。
- `nodes.json`（v0.2）：IP 积累库。每次 list/test/pick/connect 都记一条：
  IP、国家、ISP、ISP 分类、首次见到、最后见到、最后实测、最后延迟、
  成功/失败次数、收藏标记。最多 500 条，收藏的永不淘汰。
- `isp-cache.json`（v0.2）：ISP 查询缓存（IP → isp/org/as/asname/分类，
  7 天有效），避免每次都调接口。
- `openvpn.log` / `socks-proxy.log`：日志。

## 出口模式（双出口切换，核心功能）

出口模式存在 `config.json` 的 `exit_mode` 里，由 `rf exit` 切换，
`rf singbox` 生成配置时按当前模式决定路由的 final 出站：

- `tunnel`：默认走隧道，出口是 VPNGate 住宅 IP，注册、解锁用它。
- `direct`：默认直连 VPS，更快，日常用它。

两种模式下 tunnel/direct 两个出站都保留在配置里，切换只是改 final，
不用重建配置。切完重跑 `rf singbox --apply` 使生效。

## CDN 优选（VMess-WS 专用，可选）

优选地址存在 `config.json` 的 `cdn_ip` / `cdn_domain` 里，由 `rf cdn` 管理。
它**只改客户端连到 VPS 的入口**，不改 sing-box 的任何入站，也不改出口 IP：

- 设了优选：客户端连 VMess-WS 时改连优选 IP（Host/SNI 还是域名）。
- 没设优选：VMess-WS 直连 VPS，平时就这样。
- 适用场景：只有当 VPS IP 被墙、连不上、或者连接不稳定时才用得上。
- 出口不变：注册时服务方看到的仍是 VPNGate 住宅出口 IP（由 exit_mode 决定）。

## 按 ISP 挑节点（v0.2 已做）

注册用的出口必须是住宅 ISP，不能是机房 IP。VPNGate CSV 里没有 ISP 字段，
所以 `rf pick` / `rf connect` 对实测过的候选节点走 ip-api.com 免费接口
批量查 ISP（无密钥，一次 POST 最多 100 个 IP，只查实测过的候选，一般
5–10 个；结果缓存 7 天）。

分类是启发式规则（`rf.py` 的 `classify_isp` + `DATACENTER_PATTERNS`）：
isp/org/asname 任一字段命中机房模式（SoftEther、云厂商、机房 ASN、
hosting/datacenter/vps/cloud 等）即判机房；查不到判未知；其余默认
住宅（家宽推定——VPNGate 节点绝大多数是志愿者家里的电脑）。
原则是只列“肯定不是家宽”的模式，宁可漏判也不错杀；误判时用 `--any`
绕过，或往模式表里补规则，不要改默认逻辑。

`rf pick` / `rf connect` 默认只留住宅和未知、排除机房，再按实测延迟排；
`--any` 不过滤。pick 和 connect 共用 `select_best()`，逻辑只写一处。

## IP 积累（v0.2 已做）

好 IP 靠长期测试沉淀，不是单次拉完。`nodes.json` 是本地积累库：
每次 list/test/pick/connect 都记节点（IP、国家、ISP、最后见到、最后实测
延迟、成功/失败次数、收藏标记），`rf list` 把已在库里的标出来
（★=收藏，·=已见过），本次没上线的已存节点单独列最后见到时间；
`rf fav <IP>` 收藏、`rf favs` 看积累成果、`rf list --saved` 只看已存
（不联网）。最多 500 条，超了按最后见到时间淘汰，收藏的永不淘汰。
面板做的时候直接读这个库，不用另起一套。

## 策略路由（v0.2.1 已做，修 2026-12-11 面板连隧道断管理链路）

2026-12-11 面板 `/api/connect` 连上节点后 SSH 和面板全断，只能去
RackNerd 控制台重启。病因：openvpn 按 VPNGate 配置执行
`redirect-gateway`，把默认路由切进隧道，管理流量回程走隧道死亡；
旧的 `keep_ssh_route` 只给 `SSH_CLIENT` 一个 IP 留 `/32` 直连路由，
面板触发时 `SSH_CLIENT` 为空，等于没保护——已删掉。

v0.2.1 的做法（顺序不能反，见 `rf.py` 的 `setup_policy_route`）：

1. openvpn 加 `--route-nopull --route-noexec`，完全不碰路由表，
   主默认路由全程不动，管理流量结构上就不可能断；
2. openvpn 起后、确认 `tun0` 存在，再建策略路由：
   `ip route add default dev tun0 table 100`、
   `ip rule add fwmark 0x1 lookup 100 priority 100`、
   `iptables -t mangle -A OUTPUT -m owner --uid-owner nobody
   -j MARK --set-mark 0x1`；
3. 隧道 SOCKS5 代理以 `nobody` 身份跑（`Popen` 的 `user="nobody"`），
   只有它的出站流量被打 mark 走 `tun0`，出口是节点 IP；其余一切
   （SSH、面板、Komari agent、openvpn 本身）走主路由表；
4. `rf disconnect` 无论状态文件在不在，都清掉策略路由残留；
   新增/删除都幂等（建之前先清残留，删时忽略不存在的报错）。

## 已知限制（v0.2.1，老实写出来）

1. 只支持 OpenVPN 隧道；SSL-VPN（全球库节点）要等 v0.3。
2. ~~`rf connect` 会改本机默认路由~~——v0.2.1 已修：主默认路由不动，
   只有 `nobody` 身份的隧道代理流量走 `tun0`（策略路由，见上节）。
3. 隧道 SOCKS5 代理是极简版：无认证、只支持 TCP CONNECT、不支持 UDP。
   只监听本机，不对外暴露。账号密码与 UDP 是 v0.3 的事。
4. VMess WS 在 v0.2 是明文 WS；上 TLS（接 acme 证书）是 v0.3。
5. Reality 公钥要由 sing-box 推导（`sing-box generate reality-keypair`），
   v0.2 只生成私钥并复用，v0.3 自动印出客户端链接。
6. 没有冷备池、没有自动刷新、没有网页面板——都在 v0.3。

## v0.3 计划

- SoftEther 直连：全球库 SSL-VPN 节点也能 `rf connect`，OpenVPN/SSL-VPN
  按实测自动选协议。
- 冷备池：默认 2–3 个备用节点，主连接断了秒切。
- 自动刷新：定时重拉节点、重测，列表永不过期；节点评分按实测速度排。
- 策略路由：只让代理流量走隧道，管理流量（面板、SSH）直连。
  ——已在 v0.2.1 做完（见“策略路由”一节），不再是 v0.3 的事。
- 代理认证与 UDP：SOCKS5 加账号密码、支持 UDP associate。
- VMess WS 上 TLS：接现成的 acme 证书；Reality 公钥自动生成并印客户端链接。
- 网页面板：节点列表、测速、切换、收藏，照着 AimiliVPN 好用的部分抄，
  只做 5 个协议，不搞 11 个。面板直接读 `nodes.json` 积累库，落地 IP
  国家可设（rn-sjc 是美国 VPS，默认落地美国）。
