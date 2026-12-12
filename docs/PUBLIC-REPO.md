# ResiFive 公开仓库内容清单（闭源发布）

ResiFive 的定位：临时要一个干净的住宅 IP 时快速拿到、用完就走，
主要用在注册和需要住宅 IP 的场景。节点是 VPNGate 公益志愿者
共享的，随时上下线、IP 随时会变，不是永久线路，不适合长期挂机。

发布模式：**源码私有，公开仓库只放文档与安装脚本，程序以
Release 二进制分发。只允许安装运行，禁止再分发。**
五合一协议层用勇哥的 sing-box-yg，节点来自 VPNGate，
致谢见 README。

## 公开仓库放什么

| 内容 | 说明 |
| --- | --- |
| `README.md` | 产品定位、功能清单、安装/卸载/用法、致谢、授权说明 |
| `install.sh` | 安装脚本：默认下载 Release 二进制包并验 SHA256 |
| `uninstall.sh` | 完整卸载：覆盖二进制与源码两种安装的残留 |
| `panel/install-panel.sh` | 面板安装脚本（二进制模式自动识别） |
| `panel/cert-renew.sh` | 面板证书续期脚本 |
| `docs/` | 公开文档（本清单、使用说明等） |
| GitHub Release 附件 | 见下节 |

## 公开仓库不放什么

- 任何 `.py` 源码：`rf.py`、`singbox.py`、`panel/panel.py`、
  `panel/setup_auth.py` 全部只在私有源码仓库。
- 面板静态文件源码目录 `panel/static/` 不单独进公开仓库，
  只随 Release 二进制包一起分发（包内是外置静态文件）。
- 测试代码、审计报告、设计内部文档（`DESIGN.md` 的内部章节、
  `tests/`、`panel/test_*.py`）。
- 构建脚本 `scripts/build-release.sh`（只在私有仓库跑）。
- 任何凭证、token、真实域名/IP、状态文件、备份文件。

注意：闭源切换前公开仓库里已经存在的旧源码，切换时须由仓库
所有者处理（删文件/重写历史/换新仓库），本清单只定今后放什么，
不自动改仓库可见性、不删历史。

## Release 附件构成

每个版本一个 Release，tag `v<版本>`（如 `v0.3.0`），附件：

| 附件 | 说明 |
| --- | --- |
| `resifive-<版本>-linux-amd64.tar.gz` | amd64 二进制包 |
| `resifive-<版本>-linux-amd64.tar.gz.sha256` | 上包的 SHA256 校验文件 |
| `resifive-<版本>-linux-arm64.tar.gz` | arm64 二进制包（如有构建） |
| `resifive-<版本>-linux-arm64.tar.gz.sha256` | 上包的 SHA256 校验文件 |

二进制包内布局（= `/opt/resifive` 安装布局，包内无 `.py` 源码，
打包脚本逐项断言）：

```
lib/rf/rf                    rf 命令行二进制(Nuitka standalone)
lib/panel/resifive-panel     面板二进制(同上)
panel/static/                面板静态文件(外置)
panel/install-panel.sh       面板安装脚本
panel/cert-renew.sh          证书续期脚本
install.sh / uninstall.sh    安装/卸载脚本
README.md / VERSION          说明与版本号
```

构建在私有仓库跑 `scripts/build-release.sh`（Nuitka 编译
rf + 面板，产出上表 tar.gz + `.sha256`）。发版时同步改
`install.sh` 里的 `RESIFIVE_VERSION` 与 Release tag 一致。

## 安装与更新检测指向

- `install.sh` 默认从公开仓库 Release 下载：
  `https://github.com/4258806/ResiFive/releases/download/v<版本>/resifive-<版本>-linux-<arch>.tar.gz`
  并下载同名 `.sha256` 校验，校验不过拒绝安装。
  可用 `RESIFIVE_VERSION` 指定版本、`RESIFIVE_RELEASE_BASE`
  指定镜像基址、`--tarball <本地包>` 离线安装（仍验 SHA256）。
- 面板「检测更新」查同一公开仓库的
  `https://api.github.com/repos/4258806/ResiFive/releases/latest`，
  只提示不自动升级，升级按部署流程手动跑新版 `install.sh`。
- `--source` 是开发模式：从同目录源码安装，只在私有源码仓库
  可用，公开仓库没有源码、跑了会如实报错。

## 授权

ResiFive 二进制只允许安装运行，禁止再分发、禁止转售。
sing-box-yg 与 VPNGate/SoftEther 的功劳归原作者，
其各自的许可证不因 ResiFive 的分发方式改变。
