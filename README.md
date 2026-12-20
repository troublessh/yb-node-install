# yb-node-install

在全新 Debian / Ubuntu（systemd）VPS 上部署 tsubasa（Yamabiko）节点，并提供移动端单列菜单管理。一键命令只装脚本和 `yb` 快捷命令，装完自动打开菜单，在菜单里手动创建节点。

核心二进制来自**上游官方 [AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) 的 GitHub Release 最新版**：安装和更新时自动查最新 tag，下载对应架构（linux amd64 / arm64）的 tar.gz，并用官方 `SHA256SUMS` 文件校验后才安装。不再使用第三方镜像的补丁构建。

## 用法

一键安装（静默，只装脚本 + `yb` 快捷命令，不自动创建节点；装完自动打开菜单）：

```bash
curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | sudo bash
```

进菜单后选 [1] 创建节点：节点名可自定义或回车随机生成，端口默认随机高位端口，核心在创建时才下载官方最新版。之后敲快捷命令进管理菜单：

```bash
sudo yb
```

带参数运行仍可一键创建节点（兼容旧用法），装完同样自动打开菜单：

```bash
curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | sudo bash -s -- --name MyNode
```

## 菜单

菜单按移动端窄屏排版：状态头每项一行，每个选项独立一行。未创建节点时状态头显示「未创建」，需节点的功能会提示先选 [1] 创建。

| 分组 | 功能 |
| --- | --- |
| 节点管理 | [1] 创建 / 重装向导（节点名可自定义或随机生成，核心装官方最新版） · [2] 查看分享链接（IPv4 + IPv6） · [3] 修改节点配置（节点名 / 端口 / 跳跃含关闭 / SNI / 伪装 quic↔obfs / 重置密钥 / WAN 网卡） · [4] 功能开关（FEC / streams / multi） |
| 服务控制 | [5] 重启 · [6] 停止 / 启动 · [7] 运行状态 · [8] 实时日志 |
| 配置与更新 | [9] 查看当前配置（密钥打码） · [10] 更新核心（查官方最新版，sha256 校验，失败回滚） · [11] 更新脚本 |
| 核心管理 | [12] 卸载节点（二次确认，连 ufw 放行和快捷命令一起清） |

改配置不重新下载二进制：改前备份，重启后验证 `tsub0`，起不来自动还原旧配置。

## 选项（CLI）

| 选项 | 说明 | 默认 |
| --- | --- | --- |
| `--name NAME` | 节点名（分享链接 `#` 后面）；菜单向导可自定义或回车随机生成 | hostname |
| `--port N` | UDP 监听端口 | 随机高位端口（40000-59999） |
| `--hop A-B` | 端口跳跃范围，`off` 关闭 | 与端口同千位段的高位范围 |
| `--sni NAME` | 握手伪装域名（`look-site`） | `www.cloudflare.com` |
| `--look quic / obfs` | 握手伪装；`obfs`（旧值 `off` 同义）走 `-obfs -obfs-prefix none` | `quic` |
| `--password PW` | 连接密钥 | 随机生成（重跑保留） |
| `--wan-if IF` | WAN 网卡 | 默认路由网卡 |
| `--status` / `--link` / `--uninstall` | 查状态 / 打印链接（v4+v6） / 卸载 | |

重跑是幂等的：没显式给的参数和密钥沿用上一次的值，已装节点的旧端口不会被强制改成高位端口。安装过程静默，不刷屏，失败才报错。功能开关（FEC / streams / multi）默认全开，在菜单 [4] 里切换；`-gateway` 是节点模式核心，不提供开关。

## 它做什么

- 查官方最新 Release，下载 `tsubasa-<版本>-linux-<架构>.tar.gz`，用官方 `SHA256SUMS-<版本>` 校验，取出 `tsubasa-tun` 装到 `/usr/local/bin/tsubasa-tun`（旧版备份为 `.bak`）
- 写 `/etc/tsubasa/tun.env`（600）：密钥 + 启动 flags + 端口 / 跳跃 / SNI / 伪装 / 网卡 / 节点名 / 开关 / 核心版本，作为唯一状态源
- 安装 systemd 单元 `tsubasa-tun.service` 与 `/usr/local/bin/tsubasa-net.sh`（iptables 端口跳跃 REDIRECT + tsub0 FORWARD 放行）
- 启动并等 `tsub0` 起来；分享链接在菜单 [2] 查看（IPv4 + IPv6）
- ufw 已启用时自动放行端口；卸载时同步删除放行规则
- 把脚本自身装为快捷命令 `/usr/local/bin/yb`

## 要求

- Debian / Ubuntu + systemd，root 运行
- 内核支持 TUN（`/dev/net/tun`）
- 容器环境请用 docker 方案，不用本脚本

## 卸载

```bash
sudo yb   # 菜单 [12]，二次确认
# 或
sudo bash yamabiko-node-install.sh --uninstall
```

## 上游与致谢

- 协议与核心：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)（客户端 [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)），核心为 PolyForm Noncommercial 许可，个人非商业使用
- 原安装脚本：[jidori0527/yamabiko-node-install](https://github.com/jidori0527/yamabiko-node-install)，本仓库为其 fork 的菜单化改造
- 菜单交互（状态头 + 分组编号菜单）参考 [0xdabiaoge/singbox-lite](https://github.com/0xdabiaoge/singbox-lite)，代码为本项目重写
