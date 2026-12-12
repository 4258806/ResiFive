# ResiFive

VPNGate 免费住宅 IP 节点管理 + sing-box 五合一协议，一个工具全包。

**定位：临时要一个干净的住宅 IP 时快速拿到、用完就走，主要用在注册和需要住宅 IP 的场景。节点是 VPNGate 公益志愿者共享的，随时上下线、IP 随时会变，不是永久线路，不适合长期挂机。**

- **下层**：拉 VPNGate 的免费节点（志愿者共享的住宅 IP），从本机实测延迟和端口，挑最快的连上，断了自动重选；出口是一个本地 SOCKS5 代理。
- **上层**：sing-box 五合一协议——VLESS TLS、VMess WS、Hysteria2、TUIC、AnyTLS，出站统一走下层的隧道代理，出口就是 VPNGate 节点。
- 一个命令 `rf` 全管，不用记一堆脚本；也有全中文网页面板。

## 为什么做这个

现成的工具各有短板：AimiliVPN 的面板好用，但安装脚本只在 Ubuntu 上装 SoftEther，Debian 上全球库直接报“组件未安装”；九合一协议太多，11 个里一半用不上。ResiFive 只做 5 个最常用的协议，Debian 和 Ubuntu 从一开始就都支持，端口默认值冻结但用户可自由改（改完自动同步），缺什么组件一键装上。

## 安装

目标机 Debian 13 或 Ubuntu 22.04/24.04，root 跑：

```bash
bash install.sh
```

源码私有，公开仓库只放 README/安装脚本/文档，程序以 Release 二进制分发（只允许安装运行，禁止再分发；清单见 [docs/PUBLIC-REPO.md](docs/PUBLIC-REPO.md)）。安装脚本默认下载官方 Release 二进制包并验 SHA256，校验不过拒绝安装：

```bash
bash install.sh --tarball resifive-<版本>-linux-amd64.tar.gz  # 本地包离线装(仍验 SHA256)
bash install.sh --source   # 开发模式:从同目录源码装(仅私有源码仓)
```

安装脚本会：

1. 装基础依赖（openvpn、curl、jq、python3、openssl 等）。
2. 装 SoftEther 客户端——Ubuntu 走 apt，Debian 走源码编译（Debian 仓库里没有这个包）。
3. 调勇哥的 sing-box-yg 安装器装 sing-box（固定到已核实的 commit，下载后验 SHA256 再执行）。
4. 把 ResiFive 二进制装到 `/opt/resifive`，`rf` / `resifive-panel` 命令链到 `/usr/local/bin`。

重复跑没事，每一步都先检查装没装，装过就跳过。面板「检测更新」查公开仓库 Releases，只提示不自动升级。

## 网页面板

命令行之外还有一个全中文网页版面板，装在同一台机器上，走 nginx + HTTPS（二进制模式自动识别）：

```bash
PANEL_DOMAIN=你的域名 bash panel/install-panel.sh
```

面板功能：

- 节点主页：当前出口详情卡、落地/全球库状态条、节点列表（国家/协议/IP 类型/延时/速度/评分筛选，机房节点不显示）、收藏与积累库、收藏备注、时区当地时间提示。
- 用途预设：一键应用注册/日常等代理设置组合（国家跟随优先国家）。
- 节点综合评分：纯净度 + 延时 + 速度 + 历史存活率加权，纯净分直接进列表。
- IP 纯净度：ip-api + proxycheck.io 双源交叉 + DNSBL 黑名单检测，逐项扣分不黑盒。
- 出口历史：每次用过的出口 IP、时长、备注，注册前查这个 IP 以前用过没有。
- 一键换同国家下一个、网站连通检测、经隧道实测速度。
- 代理设置：路由模式、门槛、屏蔽列表、端口自由改、SOCKS5 口令自动同步、订阅地址（HTTPS + token 路径）。
- 管理员菜单弹窗：仪表盘、网页安全、代理设置、出口历史、网关自检、资源共享、今日运行日志、备份恢复、检测更新。
- 备份恢复：代理设置/积累库/订阅 token/五合一凭证/端口/屏蔽列表/出口历史一键导出为单个文件（SHA256 清单校验，可选口令加密）；导入二次确认、恢复前自动备份当前配置，校验不通过拒绝且不破坏现有数据。不填口令是含凭证的明文，务必妥善保管。
- 缺组件一键安装、后台全球库检测、冷备池自动故障切换。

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
rf detect                # 手动跑一轮检测（每国 6 个，端口+延时，不建隧道）
rf detect --full         # 全量检测积累库里全部节点
rf detect --interval 6   # 改自动检测间隔（1/2/3/6/12/24 小时；内存 <2GB 不能选 1/2）
rf detect --daemon       # 前台常驻：按间隔自动跑检测
rf nodes                 # 看积累库统计（总数/国家/类型/收藏）
rf mode [manual|auto]    # 查看/切换手动/自动模式（自动：主节点断了切冷备）
rf standby               # 看冷备池状态（主节点 + 2–3 个冷备）
rf standby --rebuild     # 重建冷备池
rf watchdog --once       # 跑一次看门狗（隧道健康检查，自动模式下会切冷备）
rf ports show            # 看当前端口
rf ports set vless 19097 # 改一个协议端口（自动同步 sing-box 配置与订阅链接）
rf ports sync            # 从 sing-box 配置反向同步端口
rf sub                   # 看订阅地址（HTTPS + token 路径，填到客户端订阅里）
rf sub rotate            # 轮换订阅 token（应急用，旧地址立即失效，须更新客户端）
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

## 端口（用户可改，v0.3 起不再冻结）

默认端口（`singbox.py` 的 `PORTS`）：

| 用途 | 默认端口 |
| --- | --- |
| 隧道 SOCKS5 代理（只监听本机） | 11801 |
| VLESS | 19097 |
| VMess WS | 2052 |
| Hysteria2 | 34207 |
| TUIC | 47972 |
| AnyTLS | 61191 |

面板（代理设置页）或 `rf ports set <协议> <端口>` 都能改，改完自动
同步到 sing-box 配置、订阅链接与 SOCKS5 客户端；`rf ports sync`
可从 sing-box 配置反向同步。改端口时不能撞 80/443/1114/8500/8501/
8443/8444/10637/18081 这几个保留端口，也不能两个协议用同一个端口。
SOCKS5 用户名/密码在面板代理设置页改，改完自动同步到五合一节点配置。

## 致谢

- **yonggekkk/sing-box-yg**：五合一协议脚本，sing-box 内核与 `sb` 管理命令都由它安装；五合一本身的功劳是勇哥的。
- **VPNGate + SoftEther**：节点全部来自 VPNGate 公开接口，SoftEther 是筑波大学的开源项目。
- **AimiliVPN**：面板设计（筛选、收藏、测速、延时显示）的参考。

## 授权与闭源发布

ResiFive 源码私有，公开仓库只放 README/安装脚本/文档 + Release 二进制（Nuitka 编译的 `rf` 与面板，包内无 `.py` 源码）。**只允许安装运行，禁止再分发、禁止转售。**公开仓库放什么、不放什么、Release 附件构成见 [docs/PUBLIC-REPO.md](docs/PUBLIC-REPO.md)。

五合一协议层用勇哥的 sing-box-yg、节点来自 VPNGate，功劳归原作者，其各自的许可证不因 ResiFive 的分发方式改变。

## 路线图

见 [DESIGN.md](DESIGN.md)。v0.1 是命令行版；v0.2 加按 ISP 挑节点和 IP 积累；网页面板与完整卸载已随 v0.2 一起交付；v0.2.1 修策略路由（隧道不再切默认路由，管理流量隔离）；v0.2.2 加 `rf ports sync`/`rf subfix`（端口同步与订阅重写）；v0.2.3 修 Reality 公钥错配与自签证书 SAN；v0.2.4 换 LE 证书与 google.com 握手目标；v0.2.5 订阅 URL 防五合一脚本污染；v0.2.6 修 Reality 握手 server 带端口；v0.2.7 握手目标改 IP 绕 DNS；v0.2.8 TUIC 补 ALPN h3；v0.2.9 VLESS 改 Reality 为标准 TLS（Xray 不兼容 Reality）；v0.2.10 面板 CSRF 修（新标签页先问服务端拿 token）；v0.2.11 连隧道先验证通路、不过自动换下一个候选；v0.3（2026-12-12 沙箱已做完，未部署）：后台节点检测、冷备池 + 自动故障切换、面板对标（节点列表/网关自检/日志/管理员菜单/代理设置/资源共享）、端口自由改、口令自动同步、完整卸载，以及审计 68 项的复审结论（第一轮复审：48 项完全修好、2 项基本修好、10 项部分修好、2 项修得不对、1 项 H17 当时没修好、5 项待真机部署；第二至第四轮修复与验证已完成，H17 已按用户定的方案实现（订阅改走 HTTPS + 长随机 token 路径，关闭明文 HTTP 订阅端口，轮换仅手动应急），待部署验证，详见 DESIGN.md“安全审计修复”一节）；v0.3 剩下 SoftEther 直连未做。
