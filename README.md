# yb-node-install

在全新 Debian / Ubuntu（systemd）或 Alpine（OpenRC）VPS 上部署 tsubasa（Yamabiko）节点，并提供移动端单列多级菜单管理。一键命令只装脚本和 `yb` 快捷命令，装完自动打开菜单，在菜单里手动创建节点。2.6.0 起支持中继 / 落地：落地机生成对接码，中转机粘贴对接码创建中继入口，生成带 `via=` 的链式链接。一台机可同时跑 1 个节点 + 可选落地 + 可选 1 条中继。核心是静态链接二进制，glibc / musl 都能直接跑，Alpine 不需要 gcompat。

核心二进制来自**上游官方 [AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) 的 GitHub Release 最新版**：安装和更新时自动查最新 tag，下载对应架构（linux amd64 / arm64）的 tar.gz，并用官方 `SHA256SUMS` 文件校验后才安装。不再使用第三方镜像的补丁构建。

**代际注意（310 起）**：版本号第一段按 10 跳变（300.x 与 301.01 同代互通，310.x 是新一代、线缆协议 v2）。跨代时服务端与 yamabiko 客户端**必须一起升级**，旧客户端连不上新服务端（日志会写明），反之亦然；分享链接本身不变，客户端升完用原链接即可。脚本 2.5.0 起，菜单 [4]-[1] 更新核心或 [1]-[1] 重装跨代时会先警告并要确认。建议顺序：先把 yamabiko 客户端升到同代，再升服务端节点（或反过来紧接着升），中间断连属正常。`-cc` pacing 在 310 已修稀疏流量压断隧道的问题，但仍是实验性且 `-multi` 服务端不 pace 下行，脚本不给服务端加 `-cc`；客户端想试在 yamabiko 配置开 `[cc] enabled`。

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

进菜单后选 [1]-[1] 创建节点：只问节点名（回车随机生成），其余全默认（随机高位端口/跳跃、quic 伪装、按出口地自动探测选 SNI、随机密钥、默认网卡），核心在创建时才下载官方最新版；创建成功直接打印分享链接，之后可在菜单 [1]-[3] 改配置、[1]-[4] 开关自行调整。之后敲快捷命令进管理菜单：

```bash
sudo yb
```

带参数运行仍可一键创建节点（兼容旧用法），装完同样自动打开菜单：

```bash
curl -fsSL https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh | sudo bash -s -- --name MyNode
```

## 菜单

菜单按移动端窄屏排版：顶部 YB ASCII LOGO + 双线框标题，青绿色主题（分组 / 编号着色，服务运行中绿点、未运行 / 未创建红点，卸载项红色；非终端输出或设了 `NO_COLOR` 时自动关颜色，分享链接行不带颜色码方便复制）。状态头每项一行、只显示系统 / 脚本 / 核心 / 服务状态，落地 / 中继已开启时各多一行，没开不显示；每个选项独立一行，菜单项不带括号说明。节点 / 端口 / 跳跃 / 伪装 / SNI / 开关等详情在 [1]-[5] 查看当前配置里完整显示。未创建节点时状态头显示「未创建」，需节点的功能会提示先选 [1]-[1] 创建。

| 主菜单 | 子菜单 |
| --- | --- |
| [1] 节点管理 | [1] 创建 / 重装节点 · [2] 查看分享链接 · [3] 修改节点配置 · [4] 功能开关 · [5] 查看当前配置 |
| [2] 服务控制 | [1] 重启服务 · [2] 停止 / 启动服务 · [3] 查看运行状态 · [4] 查看实时日志 |
| [3] 中继配置 | [1] 中转机 · [2] 落地机 |
| [4] 更新 | [1] 更新核心 · [2] 更新脚本 |
| [5] 卸载节点 | 二次确认 |
| [0] 退出 | |

- [1]-[1] 创建 / 重装节点：只问节点名、回车随机，其余全默认，成功打印分享链接
- [1]-[2] 查看分享链接：列表模式，节点名 + UDP 端口一行，IPv4 / IPv6 链接各一行，v6 链接节点名带 `-V6` 后缀区分
- [1]-[3] 修改节点配置：节点名 / 端口 / 跳跃含关闭 / 伪装 quic↔obfs / 重置密钥 / WAN 网卡；SNI 按出口地自动选定，不提供手动配置
- [1]-[4] 功能开关：FEC / streams / multi 多客户端
- [1]-[5] 查看当前配置：密钥打码
- [2]-[3] 查看运行状态：节点 / 落地 / 中继三行，含状态 / 时长 / 监听 / tsub0 / 最近日志
- [2]-[4] 查看实时日志：Ctrl+C 返回本级
- [3]-[1] 中转机：[1] 创建中继 · [2] 查看链式链接 · [3] 删除中继
- [3]-[2] 落地机：[1] 开启落地 / 查看对接码 · [2] 重置链密码 · [3] 关闭落地
- [4]-[1] 更新核心：查官方最新版，sha256 校验，更新后自动重启服务并验证，失败回滚；跨代升级先警告确认，客户端须同代
- [4]-[2] 更新脚本：成功后自动退出，重新敲 `yb` 进新版
- [5] 卸载节点：连中继服务、落地放行、ufw 放行和快捷命令一起清

改配置不重新下载二进制：改前备份，重启后验证 `tsub0`，起不来自动还原旧配置。

## 中继 / 落地

落地机先有节点（quic 伪装），在 [3]-[2]-[1] 开启落地：carry 端口与链密码全自动，状态写进 `tun.env`，之后任何菜单改配置都保留，不会被冲掉；旧版手动加的 carry 配置升级脚本后自动收编。开启后输出一行对接码（`YB1.` + base64url JSON，含落地名 / IPv4+IPv6 双地址 / carry 端口 / 链密码 / 节点密码 / SNI / 核心版本 / FEC），不加密，按分享链接同等保密。开启后会打印云安全组放行提醒（具体 carry UDP 端口）：云厂商安全组在机器外面，脚本管不到，没放行会连不上且本机无日志。

中转机在 [3]-[1]-[1] 粘贴对接码（也可手动输入落地信息）：连落地机不问地址族，默认用 IPv4，纯 IPv6 落地机才用 IPv6；只选中转入口类型——本机双栈（含 NAT 候选）时选「IPv4 优先」（用 v4 做入口）或「IPv6 优先」（用 v6 做入口），单栈自动定、不多问；再问中继名（回车默认 `<落地名>-via-<本机名>`）。入口判定含 NAT 探测：网卡只有私网 IPv4、公网 IPv4 靠 1:1 NAT 映射入站的机器（如 OCI）会探出口公网 IPv4 作为入口候选，也能选 IPv4 优先——这类候选标注「NAT 探测」且默认 IPv6 优先（探测只证明出口、入站通不通验不了，共享 NAT 出口别选 IPv4 优先，想用明确选 1）；网卡真有公网 IPv4 时默认 IPv4 优先。纯 v6 + WARP 出口的机器不给 IPv4 候选（WARP 出口不是入站地址）。1:1 NAT 落地机的对接码也带探测到的公网 IPv4，中转机默认就用它连落地，打印对接码时会警告先确认公网 IP 已映射入站。选定入口族与地址存进 `middle.env`。创建前按对接码校验核心代际与 FEC 一致性，不一致先警告确认。端口段自动分配并查冲突，SNI 按中转机出口地自动探测，创建成功直接打印带 `via=` 的链式链接（只出选定入口族一条）和云安全组放行提醒（具体跳跃端口段），导入客户端即可。节点、落地、中继三者端口段互斥、状态文件分离，互删不影响；卸载时一并清理。

无 AVX2 的 x86_64 机器新建节点 FEC 默认关并提醒客户端同步关；中继机无 AVX2 时链 FEC 默认关并警告兼容性待真机验证，连不上改回开链 FEC 再测。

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

重跑是幂等的：没显式给的参数和密钥沿用上一次的值，已装节点的旧端口不会被强制改成高位端口。安装过程只有一行动态进度（检查系统 / 探测出口地 / 下载核心 / 校验 / 启动服务），不刷屏，失败才报错。功能开关（streams / multi）默认全开，FEC 默认开、无 AVX2 的 x86_64 机器新建节点默认关，在菜单 [1]-[4] 里切换。其中 multi 是多客户端（一个节点服务多个客户端），不是多路径。注意 FEC 必须两端一致，分享链接不带 fec：在菜单 [1]-[4] 切换 FEC 后，客户端 fec 需同步开关，请重新导入链接或改客户端配置。

SNI 自动探测：创建新节点时查公网出口国家（ipapi.co，失败换 ip-api.com，5 秒超时），按内置候选表选当地常见大站域名——US `www.microsoft.com`、CA `www.cbc.ca`、GB `www.bbc.co.uk`、DE `www.telekom.de`、FR `www.orange.fr`、NL `www.kpn.com`、CH `www.swisscom.ch`、SE `www.svt.se`、JP `www.sony.co.jp`、HK `www.mtr.com.hk`、TW `www.cht.com.tw`、SG `www.singtel.com`、KR `www.naver.com`、AU `www.telstra.com.au`、IN `www.airtel.in`、BR `www.globo.com`；未收录或探测失败兜底 `www.cloudflare.com`，不阻塞创建。结果写进 env，分享链接带 `sni` 参数；已有节点重装不重新探测、沿用原 SNI。当前 SNI 在菜单 [1]-[5] 查看。

## IPv6

服务端 TUN 用双地址 `10.9.0.1/24,fd09::1/64`，启用内层 IPv6 路由（官方核心 300.04 起支持，本脚本装的始终是官方最新版）：`-gateway` 对 v6 网段自己做转发 + masquerade（ip6tables/nft）；端口跳跃 REDIRECT 由脚本 v4/v6 对称下（iptables + ip6tables，规则写入后回读校验）——客户端带 hop 连 v6 跳跃端口也要转发到监听端口，缺这条 v6 会回 ICMPv6 port unreachable。ip6tables 不可用时只警告不阻塞，v4 节点照常能用、v6 直连监听端口不受影响，只是 v6 跳跃不可用。分享链接不带 IPv6 路由配置，yamabiko 客户端要手动加：

```toml
route.ipv6 = "tunnel"
tun-addr = "10.9.0.2/24,fd09::2/64"
```

已有节点纯更新脚本不会动运行中的配置；重装、改配置、切换开关或更新核心重写 flags 时会自动补上 v6 双地址（会重启服务），之后客户端加上面两行即可走 v6。当前 tun 地址在菜单 [1]-[5] 查看。分享链接的公网 IPv6 经 api6.ipify.org 等 v6 接口探测（旧版误用只有 A 记录的 api.ipify.org 导致探不到），接口全挂时兜底读本机网卡 global v6 地址。

分享链接口径：**只有接口上有公网 IPv4 才出 v4+v6 双链接；没有公网 v4 一律只出 IPv6 一条**——纯 v6 机、WARP 做 v4 出口的机器、内网/NAT v4（接口地址是 10/172.16/192.168/100.64 CGNAT 等私网段）都只打印 IPv6 行，不拿私网地址或 NAT/WARP 出口 IP 拼假 v4 链接。1:1 NAT 映射公网 IP 但接口是私网地址的机器（如 OCI）节点分享链接按此口径也只出 IPv6。例外是中转入口类型：用户明确选「IPv4 优先」时，脚本会把 NAT 探测到的公网 IPv4 作为候选摆出来选（标注「NAT 探测」、默认 IPv6 优先），选了才出 IPv4 链式链接；落地地址则默认 IPv4、纯 IPv6 落地机才用 IPv6，见上「中继 / 落地」。

纯 v6 机必须有 v4 出口才能建节点：核心 `-gateway` 只看 main 表的 v4 默认路由，纯 v6（哪怕 v6 默认路由正常）找不到就直接退出、服务崩溃重启。给这类机器配 WARP 等 v4 出口后（wg-quick 策略路由、v4 默认只在表 51820 这类），脚本会自动把策略路由的 v4 默认镜像一条进 main 表（`default dev <出口网卡> metric 9999 proto 196`，高 metric 不抢原生默认；net.sh 在每次启动的 ExecStartPre/start_pre 里补，重启不丢，卸载时按签名清掉），入站走 v6、v4 出口走 WARP。main 表和策略路由都没有 v4 默认时，创建节点会明确报错提示先配 v4 出口，不会让服务进崩溃循环。内网 v4 机器只要 main 表有 v4 默认路由（经内网网关 NAT 出去）就能正常建，只是链接只出 IPv6。

## 它做什么

- 查官方最新 Release（走 `releases/latest` 跳转拿 tag，不用 GitHub API，WARP 等共享出口不会被 API 限流卡住），下载 `tsubasa-<版本>-linux-<架构>.tar.gz`，用官方 `SHA256SUMS-<版本>` 校验（只抽对应压缩包那一行喂 `sha256sum -c -`，BusyBox / GNU 都认，Alpine 不用装 coreutils；校验失败会把 sha256sum 原始输出打出来，区分哈希不一致和工具报错），取出 `tsubasa-tun` 与 `tsubasa-middle` 装到 `/usr/local/bin/`（旧版备份为 `.bak`，middle 缺失只警告）
- 写 `/etc/tsubasa/tun.env`（600）：密钥 + 启动 flags + 端口 / 跳跃 / SNI / 伪装 / 网卡 / 节点名 / 开关 / 核心版本，作为唯一状态源
- 安装服务单元（systemd：`tsubasa-tun.service`；Alpine/OpenRC：`/etc/init.d/tsubasa-tun`，supervise-daemon 守护、日志落 `/var/log/tsubasa-tun.log`、开机自启）与 `/usr/local/bin/tsubasa-net.sh`（先处理 v4 出口：main 表无 v4 默认但策略路由有则镜像进 main 表、都没有则报错退出不让核心崩溃循环；再下 iptables/ip6tables 端口跳跃 REDIRECT 双栈对称 + tsub0 FORWARD 放行，规则写入后回读校验，缺 xt_REDIRECT 等模块会明确报错而不是静默失败；v6 跳跃规则写不进去只警告不阻塞）
- 启动并等 `tsub0` 起来；菜单创建成功后直接打印分享链接列表，也可在菜单 [1]-[2] 查看（列表模式：第一行节点名 + UDP 端口，IPv4 / IPv6 链接各一行，v6 链接节点名带 `-V6` 后缀）
- ufw 已启用时自动放行端口（Alpine 无 ufw，自动跳过）；卸载时同步删除放行规则、镜像进 main 表的 v4 默认路由、服务单元、日志和快捷命令
- 把脚本自身装为快捷命令 `/usr/local/bin/yb`

## 要求

- Debian / Ubuntu + systemd，或 Alpine + OpenRC，root 运行
- 内核支持 TUN（`/dev/net/tun`）和 iptables / ip6tables（v4/v6 端口跳跃都需要 xt_REDIRECT / multiport 模块，v6 缺模块只警告、v4 不受影响；内层 v6 masquerade 由核心用 ip6tables 下规则）
- 容器环境请用 docker 方案，不用本脚本（脚本会检测 init，既不是 systemd 也不是真正在跑的 OpenRC 就报错退出）

## 卸载

```bash
sudo yb   # 菜单 [5]，二次确认
# 或
sudo bash yamabiko-node-install.sh --uninstall
```

## 上游与致谢

- 协议与核心：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)（客户端 [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)），核心为 PolyForm Noncommercial 许可，个人非商业使用
- 原安装脚本：[jidori0527/yamabiko-node-install](https://github.com/jidori0527/yamabiko-node-install)，本仓库为其 fork 的菜单化改造
- 菜单交互（状态头 + 多级编号菜单）与落地 / 中转对接码思路参考 [0xdabiaoge/singbox-lite](https://github.com/0xdabiaoge/singbox-lite)，代码为本项目重写
