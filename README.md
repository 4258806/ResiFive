# ResiFive

VPNGate 免费住宅 IP 节点管理 + sing-box 五合一协议，一个工具全包。

- **下层**：拉 VPNGate 的免费节点（志愿者共享的住宅 IP），从本机实测延迟和端口，挑最快的连上，断了自动重选；出口是一个本地 SOCKS5 代理。
- **上层**：sing-box 五合一协议——VLESS Reality、VMess WS、Hysteria2、TUIC、AnyTLS，出站统一走下层的隧道代理，出口就是 VPNGate 节点。
- 一个命令 `rf` 全管，不用记一堆脚本。

## 为什么做这个

现成的工具各有短板：AimiliVPN 的面板好用，但安装脚本只在 Ubuntu 上装 SoftEther，Debian 上全球库直接报“组件未安装”；九合一协议太多，11 个里一半用不上。ResiFive 只做 5 个最常用的协议，Debian 和 Ubuntu 从一开始就都支持，代理端口定死永不改版，缺什么组件一键装上。

## 安装

目标机 Debian 13 或 Ubuntu 22.04/24.04，root 跑：

```bash
bash install.sh
```

安装脚本会：

1. 装基础依赖（openvpn、curl、jq、python3、openssl 等）。
2. 装 SoftEther 客户端——Ubuntu 走 apt，Debian 走源码编译（Debian 仓库里没有这个包）。
3. 调勇哥的 sing-box-yg 安装器装 sing-box（每次都从 GitHub 主分支拉最新版）。
4. 把 `rf` 命令装到 `/usr/local/bin/rf`。

重复跑没事，每一步都先检查装没装，装过就跳过。

## 网页面板

命令行之外还有一个网页版面板（Python 标准库，不用额外依赖），装在同一台机器上，走 nginx + HTTPS：

```bash
PANEL_DOMAIN=你的域名 bash panel/install-panel.sh
```

面板功能：隧道状态与当前节点/出口 IP、五合一协议状态与端口、节点列表（国家/ISP/延迟筛选、测试/连接/断开）、收藏与积累库、出口切换、落地国家设置、CDN 优选设置、缺组件一键安装。

面板账号密码只存哈希，第一次安装时生成强密码并只打印一次；登录失败 5 次锁定 30 分钟，会话超时自动失效。

## 卸载

能安装就必须有完整的卸载命令。`uninstall.sh` 和 `install.sh` 对应，覆盖安装脚本与面板装过的所有东西，删完逐项核实并打印清单：

```bash
bash uninstall.sh --dry-run   # 先看一遍会删什么，不动真格
bash uninstall.sh             # 交互式，每一步先确认
bash uninstall.sh --yes       # 不交互确认
bash uninstall.sh --purge     # 同时删数据（节点积累库、配置、凭证）；默认保留
bash uninstall.sh --remove-singbox  # 用 sing-box-yg 自带卸载删掉整个 sing-box；默认只恢复原配置
bash uninstall.sh --remove-cert     # 删 Let's Encrypt 证书；默认保留
```

卸载不动 Komari agent、TcpQuality 探针、fail2ban、系统配置、SSH 配置；Let's Encrypt 证书默认保留。

## 用法

```bash
rf selftest              # 离线自测，不联网
rf list --country JP,KR --top 10    # 列出候选节点（★=收藏，·=已在积累库）
rf list --saved          # 只看已积累的节点（不联网）
rf test --country JP --top 5        # 本机 ping + 端口探测，看真实延迟和 ISP
rf pick --country JP --out node.ovpn  # 按实测挑最优，默认只挑住宅 ISP
rf pick --any            # 任何 ISP 都要（包括机房 IP）
rf connect --yes         # 连上最快节点（需 root；v0.2.1 起主默认路由不动，只有隧道代理走 tun0）
rf status                # 当前隧道与节点
rf disconnect            # 断开隧道
rf singbox --apply       # 生成五合一配置，写到 sing-box 并重启
rf exit [tunnel|direct]  # 查看/切换出口模式
rf cdn [show|set <IP>|clear]  # 设置 CDN 优选地址（VMess-WS 专用，可选）
rf fav <IP>              # 收藏一个已测过的节点
rf unfav <IP>            # 取消收藏
rf favs                  # 列出已积累的节点（收藏优先）
```

连上之后，客户端填五合一的节点就能用。

## 出口切换（核心功能）

两个出口，随时切：

```bash
rf exit            # 查看当前出口模式
rf exit tunnel     # 住宅 IP 出口：走 VPNGate 隧道，注册、解锁用它（默认）
rf exit direct     # VPS 直连出口：更快，日常用它
```

切完重跑 `rf singbox --apply` 使生效。配置生成时按当前模式决定出站走隧道还是直连。

## CDN 优选（VMess-WS 专用，可选）

只有当 VPS IP 被墙、连不上、或者连接不稳定时才用得上，平时不用：

```bash
rf cdn set 104.16.0.1 --domain example.com   # 设置优选 IP
rf cdn              # 查看当前是否已设置
rf cdn clear        # 清除
```

重要：**优选改的是客户端连到 VPS 的入口，不是出口 IP**。客户端改连优选 IP 进 VPS（Host/SNI 还是域名），注册时服务方看到的仍是 VPNGate 住宅出口 IP，这一点不会变。别误以为优选能换出口 IP。

注意：

- CSV 里的 Ping/速度是 VPNGate 日本侧测的，到你机器的真实延迟一定要用 `rf test` 从本机测。
- 节点是志愿者共享的，随时上下线，住宅 IP 也随时会变，列表只是快照，要定时重拉重测。
- `rf connect` 不改本机默认路由（v0.2.1 起用策略路由：只有 `nobody` 身份的隧道代理流量走 `tun0`，SSH/面板/Komari 走主路由）；v0.2 及之前会切默认路由，面板触发时曾把管理链路顶断。

## 按 ISP 挑节点（v0.2）

注册用的出口必须是住宅 ISP，不能是机房 IP。VPNGate 的 CSV 里没有 ISP 字段，`rf pick` / `rf connect` 会对实测过的候选节点走 ip-api.com 免费接口批量查 ISP（无密钥，结果缓存 7 天），认出 SoftEther、云厂商、机房 ASN 后排除，只留住宅 ISP 的节点，再按实测延迟排：

```bash
rf pick                  # 默认：只挑住宅 ISP
rf pick --any            # 任何 ISP 都要（包括机房 IP）
rf connect --any         # 连线时也一样
```

分类是启发式规则（见 `rf.py` 里的 `classify_isp` 和 `DATACENTER_PATTERNS`）：只列“肯定不是家宽”的模式，宁可漏判也不错杀；默认是家宽推定。误判时用 `--any` 绕过，或在代码里补规则。

## IP 积累（v0.2）

好 IP 靠长期测试沉淀，不是单次拉完。每次 `list` / `test` / `pick` / `connect` 都把节点记进 `~/.local/share/resifive/nodes.json`（IP、国家、ISP、最后见到、最后实测延迟、成功/失败次数、收藏标记），最多存 500 条，收藏的永不淘汰：

```bash
rf list --saved          # 只看已积累的节点（不联网）
rf fav 219.100.37.194    # 收藏一个已测过的节点
rf favs                  # 列出已积累的节点（收藏优先）
rf unfav 219.100.37.194  # 取消收藏
```

`rf list` 会把已在库里的节点标出来（★=收藏，·=已见过），本次没上线的已存节点也会单独列出最后一次见到时间。

## 端口（冻结，永不改版）

| 用途 | 端口 |
| --- | --- |
| 隧道 SOCKS5 代理（只监听本机） | 11801 |
| VLESS Reality | 14443 |
| VMess WS | 14444 |
| Hysteria2 | 14445 |
| TUIC | 14446 |
| AnyTLS | 14447 |

端口常量只在 `singbox.py` 的 `PORTS` 里定义一处。改端口宁可大版本号升级加明确通告，也不悄悄换。

## 致谢

- **yonggekkk/sing-box-yg**：五合一协议脚本，sing-box 内核与 `sb` 管理命令都由它安装；五合一本身的功劳是勇哥的。
- **VPNGate + SoftEther**：节点全部来自 VPNGate 公开接口，SoftEther 是筑波大学的开源项目。
- **AimiliVPN**：面板设计（筛选、收藏、测速、延时显示）的参考。

## 许可证

GPL-3.0（与 sing-box-yg 一致）。

## 路线图

见 [DESIGN.md](DESIGN.md)。v0.1 是命令行版；v0.2 加按 ISP 挑节点和 IP 积累；网页面板与完整卸载已随 v0.2 一起交付；v0.2.1 修策略路由（隧道不再切默认路由，管理流量隔离）；v0.2.2 加 `rf ports sync`/`rf subfix`（端口同步与订阅重写）；v0.2.3 修 Reality 公钥错配与自签证书 SAN；v0.2.4 换 LE 证书与 google.com 握手目标；v0.2.5 订阅 URL 防五合一脚本污染；v0.2.6 修 Reality 握手 server 带端口；v0.2.7 握手目标改 IP 绕 DNS；v0.2.8 TUIC 补 ALPN h3；v0.2.9 VLESS 改 Reality 为标准 TLS（Xray 不兼容 Reality）；v0.3 加 SoftEther 直连、冷备池、自动刷新。
