# yb-node-install

在全新 Debian / Ubuntu（systemd）或 Alpine（OpenRC）VPS 上部署 tsubasa（Yamabiko）节点，并提供移动端单列菜单管理。一键命令只装脚本和 `yb` 快捷命令，装完自动打开菜单，在菜单里手动创建节点。核心是静态链接二进制，glibc / musl 都能直接跑，Alpine 不需要 gcompat。

核心二进制来自**上游官方 [AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) 的 GitHub Release 最新版**：安装和更新时自动查最新 tag，下载对应架构（linux amd64 / arm64）的 tar.gz，并用官方 `SHA256SUMS` 文件校验后才安装。不再使用第三方镜像的补丁构建。

**代际注意（310 起）**：版本号第一段按 10 跳变（300.x 与 301.01 同代互通，310.x 是新一代、线缆协议 v2）。跨代时服务端与 yamabiko 客户端**必须一起升级**，旧客户端连不上新服务端（日志会写明），反之亦然；分享链接本身不变，客户端升完用原链接即可。脚本 2.5.0 起，菜单 [10] 更新核心或 [1] 重装跨代时会先警告并要确认。建议顺序：先把 yamabiko 客户端升到同代，再升服务端节点（或反过来紧接着升），中间断连属正常。`-cc` pacing 在 310 已修稀疏流量压断隧道的问题，但仍是实验性且 `-multi` 服务端不 pace 下行，脚本不给服务端加 `-cc`；客户端想试在 yamabiko 配置开 `[cc] enabled`。

## 用法

一键安装（只装脚本 + `yb` 快捷命令，不自动创建节点；安装时只有一行动态进度，装完自动打开菜单）：

Debian / Ubuntu：

```bash
curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | sudo bash
```

Alpine（默认只有 ash，先装 bash 和 curl）：

```bash
apk add --no-cache bash curl && curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | bash
```

进菜单后选 [1] 创建节点：只问节点名（回车随机生成），其余全默认（随机高位端口/跳跃、quic 伪装、按出口地自动探测选 SNI、随机密钥、默认网卡），核心在创建时才下载官方最新版；创建成功直接打印分享链接，之后可在菜单 [3] 改配置、[4] 开关自行调整。之后敲快捷命令进管理菜单：

```bash
sudo yb
```

带参数运行仍可一键创建节点（兼容旧用法），装完同样自动打开菜单：

```bash
curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | sudo bash -s -- --name MyNode
```

## 菜单

菜单按移动端窄屏排版：顶部 YB ASCII LOGO + 双线框标题，青绿色主题（分组 / 编号着色，服务运行中绿点、未运行 / 未创建红点，卸载项红色；非终端输出或设了 `NO_COLOR` 时自动关颜色，分享链接行不带颜色码方便复制）。状态头每项一行、只显示系统 / 脚本 / 核心 / 服务状态，每个选项独立一行；节点 / 端口 / 跳跃 / 伪装 / SNI / 开关等详情在 [9] 查看当前配置里完整显示。未创建节点时状态头显示「未创建」，需节点的功能会提示先选 [1] 创建。

| 分组 | 功能 |
| --- | --- |
| 节点管理 | [1] 创建 / 重装节点（只问节点名、回车随机，其余全默认，成功打印分享链接） · [2] 查看分享链接（列表模式：节点名 + UDP 端口一行，IPv4 / IPv6 链接各一行，v6 链接节点名带 `-V6` 后缀区分） · [3] 修改节点配置（节点名 / 端口 / 跳跃含关闭 / 伪装 quic↔obfs / 重置密钥 / WAN 网卡；SNI 按出口地自动选定，不提供手动配置） · [4] 功能开关（FEC / streams / multi 多客户端） |
| 服务控制 | [5] 重启 · [6] 停止 / 启动 · [7] 运行状态概览（状态 / 时长 / 监听 / tsub0 / 最近日志） · [8] 实时日志（Ctrl+C 返回菜单） |
| 配置与更新 | [9] 查看当前配置（密钥打码） · [10] 更新核心（查官方最新版，sha256 校验，更新后自动重启服务并验证，失败回滚；跨代升级先警告确认，客户端须同代） · [11] 更新脚本（成功后自动退出，重新敲 `yb` 进新版） |
| 核心管理 | [12] 卸载节点（二次确认，连 ufw 放行和快捷命令一起清） |

改配置不重新下载二进制：改前备份，重启后验证 `tsub0`，起不来自动还原旧配置。

## 选项（CLI）

| 选项 | 说明 | 默认 |
| --- | --- | --- |
| `--name NAME` | 节点名（分享链接 `#` 后面）；菜单向导可自定义或回车随机生成 | hostname |
| `--port N` | UDP 监听端口 | 随机高位端口（40000-59999） |
| `--hop A-B` | 端口跳跃范围，`off` 关闭 | 与端口同千位段的高位范围 |
| `--sni NAME` | 握手伪装域名高级覆盖（菜单不暴露） | 创建时按出口地自动探测选定，探测失败兜底 `www.cloudflare.com` |
| `--look quic / obfs` | 握手伪装；`obfs`（旧值 `off` 同义）走 `-obfs -obfs-prefix none` | `quic` |
| `--password PW` | 连接密钥 | 随机生成（重跑保留） |
| `--wan-if IF` | WAN 网卡 | 默认路由网卡（v4 优先，无 v4 默认路由时取 v6 默认路由，v6-only 机不用手动指定） |
| `--status` / `--link` / `--uninstall` | 查状态 / 打印链接列表（节点名 + 端口，v4/v6 各一行） / 卸载 | |

重跑是幂等的：没显式给的参数和密钥沿用上一次的值，已装节点的旧端口不会被强制改成高位端口。安装过程只有一行动态进度（检查系统 / 探测出口地 / 下载核心 / 校验 / 启动服务），不刷屏，失败才报错。功能开关（FEC / streams / multi）默认全开，在菜单 [4] 里切换。其中 multi 是多客户端（一个节点服务多个客户端），不是多路径。注意 FEC 必须两端一致，分享链接不带 fec：在菜单 [4] 切换 FEC 后，客户端 fec 需同步开关，请重新导入链接或改客户端配置。

SNI 自动探测：创建新节点时查公网出口国家（ipapi.co，失败换 ip-api.com，5 秒超时），按内置候选表选当地常见大站域名——US `www.microsoft.com`、CA `www.cbc.ca`、GB `www.bbc.co.uk`、DE `www.telekom.de`、FR `www.orange.fr`、NL `www.kpn.com`、CH `www.swisscom.ch`、SE `www.svt.se`、JP `www.sony.co.jp`、HK `www.mtr.com.hk`、TW `www.cht.com.tw`、SG `www.singtel.com`、KR `www.naver.com`、AU `www.telstra.com.au`、IN `www.airtel.in`、BR `www.globo.com`；未收录或探测失败兜底 `www.cloudflare.com`，不阻塞创建。结果写进 env，分享链接带 `sni` 参数；已有节点重装不重新探测、沿用原 SNI。当前 SNI 在菜单 [9] 查看。

## IPv6

服务端 TUN 用双地址 `10.9.0.1/24,fd09::1/64`，启用内层 IPv6 路由（官方核心 300.04 起支持，本脚本装的始终是官方最新版）：`-gateway` 对 v6 网段自己做转发 + masquerade（ip6tables/nft）；端口跳跃 REDIRECT 由脚本 v4/v6 对称下（iptables + ip6tables，规则写入后回读校验）——客户端带 hop 连 v6 跳跃端口也要转发到监听端口，缺这条 v6 会回 ICMPv6 port unreachable。ip6tables 不可用时只警告不阻塞，v4 节点照常能用、v6 直连监听端口不受影响，只是 v6 跳跃不可用。分享链接不带 IPv6 路由配置，yamabiko 客户端要手动加：

```toml
route.ipv6 = "tunnel"
tun-addr = "10.9.0.2/24,fd09::2/64"
```

已有节点纯更新脚本不会动运行中的配置；重装、改配置、切换开关或更新核心重写 flags 时会自动补上 v6 双地址（会重启服务），之后客户端加上面两行即可走 v6。当前 tun 地址在菜单 [9] 查看。分享链接的公网 IPv6 经 api6.ipify.org 等 v6 接口探测（旧版误用只有 A 记录的 api.ipify.org 导致探不到），接口全挂时兜底读本机网卡 global v6 地址。

分享链接口径：**只有接口上有公网 IPv4 才出 v4+v6 双链接；没有公网 v4 一律只出 IPv6 一条**——纯 v6 机、WARP 做 v4 出口的机器、内网/NAT v4（接口地址是 10/172.16/192.168/100.64 CGNAT 等私网段）都只打印 IPv6 行，不拿私网地址或 NAT/WARP 出口 IP 拼假 v4 链接。1:1 NAT 映射公网 IP 但接口是私网地址的机器（如 OCI）按此口径也只出 IPv6。

纯 v6 机必须有 v4 出口才能建节点：核心 `-gateway` 只看 main 表的 v4 默认路由，纯 v6（哪怕 v6 默认路由正常）找不到就直接退出、服务崩溃重启。给这类机器配 WARP 等 v4 出口后（wg-quick 策略路由、v4 默认只在表 51820 这类），脚本会自动把策略路由的 v4 默认镜像一条进 main 表（`default dev <出口网卡> metric 9999 proto 196`，高 metric 不抢原生默认；net.sh 在每次启动的 ExecStartPre/start_pre 里补，重启不丢，卸载时按签名清掉），入站走 v6、v4 出口走 WARP。main 表和策略路由都没有 v4 默认时，创建节点会明确报错提示先配 v4 出口，不会让服务进崩溃循环。内网 v4 机器只要 main 表有 v4 默认路由（经内网网关 NAT 出去）就能正常建，只是链接只出 IPv6。

## 它做什么

- 查官方最新 Release（走 `releases/latest` 跳转拿 tag，不用 GitHub API，WARP 等共享出口不会被 API 限流卡住），下载 `tsubasa-<版本>-linux-<架构>.tar.gz`，用官方 `SHA256SUMS-<版本>` 校验（只抽对应压缩包那一行喂 `sha256sum -c -`，BusyBox / GNU 都认，Alpine 不用装 coreutils；校验失败会把 sha256sum 原始输出打出来，区分哈希不一致和工具报错），取出 `tsubasa-tun` 装到 `/usr/local/bin/tsubasa-tun`（旧版备份为 `.bak`）
- 写 `/etc/tsubasa/tun.env`（600）：密钥 + 启动 flags + 端口 / 跳跃 / SNI / 伪装 / 网卡 / 节点名 / 开关 / 核心版本，作为唯一状态源
- 安装服务单元（systemd：`tsubasa-tun.service`；Alpine/OpenRC：`/etc/init.d/tsubasa-tun`，supervise-daemon 守护、日志落 `/var/log/tsubasa-tun.log`、开机自启）与 `/usr/local/bin/tsubasa-net.sh`（先处理 v4 出口：main 表无 v4 默认但策略路由有则镜像进 main 表、都没有则报错退出不让核心崩溃循环；再下 iptables/ip6tables 端口跳跃 REDIRECT 双栈对称 + tsub0 FORWARD 放行，规则写入后回读校验，缺 xt_REDIRECT 等模块会明确报错而不是静默失败；v6 跳跃规则写不进去只警告不阻塞）
- 启动并等 `tsub0` 起来；菜单创建成功后直接打印分享链接列表，也可在菜单 [2] 查看（列表模式：第一行节点名 + UDP 端口，IPv4 / IPv6 链接各一行，v6 链接节点名带 `-V6` 后缀）
- ufw 已启用时自动放行端口（Alpine 无 ufw，自动跳过）；卸载时同步删除放行规则、镜像进 main 表的 v4 默认路由、服务单元、日志和快捷命令
- 把脚本自身装为快捷命令 `/usr/local/bin/yb`

## 要求

- Debian / Ubuntu + systemd，或 Alpine + OpenRC，root 运行
- 内核支持 TUN（`/dev/net/tun`）和 iptables / ip6tables（v4/v6 端口跳跃都需要 xt_REDIRECT / multiport 模块，v6 缺模块只警告、v4 不受影响；内层 v6 masquerade 由核心用 ip6tables 下规则）
- 容器环境请用 docker 方案，不用本脚本（脚本会检测 init，既不是 systemd 也不是真正在跑的 OpenRC 就报错退出）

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
