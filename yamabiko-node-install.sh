#!/usr/bin/env bash
# yamabiko-node-install.sh — tsubasa (Yamabiko) 节点一键安装 + 菜单管理
#
# 支持: Debian / Ubuntu（systemd）与 Alpine（OpenRC）。核心是静态链接二进制，
#       glibc / musl 都能直接跑。
#
# 用法:
#   curl -fsSL <本脚本 raw 地址> | sudo bash   # Debian/Ubuntu: 只装脚本 + yb 快捷命令，
#                                              # 装完自动进菜单，在菜单 [1] 手动创建节点
#   apk add --no-cache bash curl && curl -fsSL <本脚本 raw 地址> | bash
#                                              # Alpine 同上（默认只有 ash，先装 bash）
#   sudo yb                                    # 管理菜单（移动端单列排版）
#   bash yamabiko-node-install.sh [选项]        # 带参数 -> 一键创建节点（兼容旧用法）
#   bash yamabiko-node-install.sh --status | --link | --uninstall
#
# 选项:
#   --name NAME       节点名（分享链接 # 后面），默认沿用已装的或 hostname；
#                     菜单创建时只问节点名（回车随机），其余全默认，
#                     创建后在菜单 [3]/[4] 自行调整
#   --port N          UDP 监听端口，默认随机高位端口（40000-59999）
#   --hop A-B         端口跳跃范围，默认与端口同千位段的高位范围；--hop off 关闭
#   --sni NAME        握手伪装域名高级覆盖（菜单不暴露）；不给则按出口地自动探测选定
#   --look quic|obfs  握手伪装，默认 quic；obfs（旧值 off 同义）走 -obfs
#   --password PW     连接密钥，默认随机（重跑保留原有密钥）
#   --wan-if IF       WAN 网卡，默认取默认路由的网卡（v4 优先，无 v4 默认路由
#                     时取 v6 默认路由，v6-only 机不用手动指定）。纯 v6 机必须
#                     有 WARP 等 v4 出口：策略路由的 v4 默认会自动镜像进 main
#                     表供核心 -gateway 用；无 v4 出口直接报错不创建。分享链接
#                     只有接口有公网 v4 才出双链接，否则只出 IPv6 一条
#   -h, --help        本帮助
#
# 核心二进制来自上游官方 AFK-in-RL/tsubasa 的 GitHub Release 最新版，
# 下载对应架构的 tar.gz 并用官方 SHA256SUMS 校验。
# 注意代际：版本号第一段按 10 跳变（300/301 同代互通，310 是新一代），
# 跨代时服务端与 yamabiko 客户端必须一起升级，旧客户端连不上新服务端
# （分享链接本身不变）。更新核心/重装跨代时脚本会先警告并要确认。
# 菜单交互参考 singbox-lite（状态头 + 分组编号菜单），代码为本项目重写。
set -uo pipefail

SCRIPT_VER="2.5.0"
UPSTREAM_REPO="AFK-in-RL/tsubasa"
SELF_RAW_URL="https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh"

# 路径（YB_TEST_ROOT 仅供本地干跑测试时把落点挪进沙盒，正常使用不要设）
ROOT_PREFIX="${YB_TEST_ROOT:-}"
ENV_DIR="$ROOT_PREFIX/etc/tsubasa"
ENV_FILE="$ENV_DIR/tun.env"
UNIT_SYSTEMD="$ROOT_PREFIX/etc/systemd/system/tsubasa-tun.service"
UNIT_OPENRC="$ROOT_PREFIX/etc/init.d/tsubasa-tun"
LOG_FILE="$ROOT_PREFIX/var/log/tsubasa-tun.log"  # OpenRC 日志文件（systemd 走 journal）
BIN="$ROOT_PREFIX/usr/local/bin/tsubasa-tun"
NETSH="$ROOT_PREFIX/usr/local/bin/tsubasa-net.sh"
YB_BIN="$ROOT_PREFIX/usr/local/bin/yb"
SVC="tsubasa-tun"
INIT=""  # systemd | openrc，detect_init 填充
# TUN 双地址（v4+v6）：官方核心 300.04 起支持内层 IPv6 路由，-gateway 对 v6
# 网段自己做转发+masquerade（ip6tables/nft）；脚本只补 v6 端口跳跃 REDIRECT
# （net.sh 里与 v4 对称），其余不下 v6 规则。
# 已有节点纯更新脚本不碰运行中的配置；重装/改配置/开关/更新核心重写 flags
# 时自动补上 v6 地址（旧核心不支持双地址时会启动失败并走回滚还原）
TUN_ADDR="10.9.0.1/24,fd09::1/64"

# ---- 全局状态（env 文件是唯一状态源，load_state 把它读进这些变量） ----
NAME=""; PORT=""; HOP=""; SNI=""; LOOK=""; PASSWORD=""; WAN_IF=""
FEC="on"; STREAMS="on"; MULTI="on"; CORE_VER=""
# V4_EGRESS_IF: main 表无 v4 默认、靠策略路由（如 WARP wg-quick 表 51820）出
# v4 时的出口网卡；net.sh 把这条默认镜像进 main 表供核心 -gateway 找路由。
# 原生双栈/内网 v4 有 main 默认时为空。env 里持久化，卸载时据此清镜像路由
V4_EGRESS_IF=""
# 镜像路由签名：metric 9999 + proto 196（自定义协议号），与系统/用户路由区分，
# net.sh 幂等检查、清旧镜像、卸载删除都认这个签名
MIRROR_METRIC=9999
MIRROR_PROTO=196
ACTION=""

# ---- 输出小工具 ----
# 青绿色主题（参考 singbox-lite）；非终端或 NO_COLOR 时自动关颜色，
# 不污染日志/管道输出，分享链接行本身永不带颜色码
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_TEAL=$'\033[36m'; C_TEAL_B=$'\033[1;36m'
  C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_DIM=$'\033[2m'; C_RST=$'\033[0m'
else
  C_TEAL=""; C_TEAL_B=""
  C_OK=""; C_WARN=""; C_ERR=""; C_DIM=""; C_RST=""
fi
# QUIET=1 时 say/ok/warn 全部静默（安装过程不刷屏），只有 err 还出声
QUIET=0
# 安装进度：一行动态更新（终端里 \r 覆写同一行，不刷屏）；
# 非终端（日志/管道）时每步一行。err/die 前自动清掉进度行
PROGRESS_ACTIVE=0
progress() {
  if [ -t 1 ]; then
    printf '\r\033[K%s' "$1"
    PROGRESS_ACTIVE=1
  else
    printf '%s\n' "$1"
  fi
}
progress_clear() {
  if [ "$PROGRESS_ACTIVE" = "1" ] && [ -t 1 ]; then printf '\r\033[K'; fi
  PROGRESS_ACTIVE=0
}
say()  { [ "$QUIET" = "1" ] || printf '%s\n' "$*"; }
ok()   { [ "$QUIET" = "1" ] || printf '%s%s%s\n' "$C_OK" "$*" "$C_RST"; }
warn() { [ "$QUIET" = "1" ] || printf '%s%s%s\n' "$C_WARN" "$*" "$C_RST"; }
err()  { progress_clear; printf '%s%s%s\n' "$C_ERR" "$*" "$C_RST" >&2; }
die()  { err "错误: $*"; exit 1; }
# 菜单排版小工具：分组标题青绿加粗、编号青绿、危险项红色
group() { printf '%s【%s】%s\n' "$C_TEAL_B" "$1" "$C_RST"; }
item()  { printf ' %s[%s]%s %s\n' "$C_TEAL" "$1" "$C_RST" "$2"; }
item_red() { printf ' %s[%s] %s%s\n' "$C_ERR" "$1" "$2" "$C_RST"; }
sep_line() { printf '%s ────────────────────%s\n' "$C_DIM" "$C_RST"; }

as_root() {
  [ -n "$ROOT_PREFIX" ] && return 0
  [ "$(id -u)" -eq 0 ] || die "需要 root 运行（sudo bash $0，或装好后 sudo yb）"
}

# ---- init 检测与服务控制抽象（systemd / OpenRC） ----
# YB_TEST_INIT 仅供本地干跑测试强制指定，正常使用不要设
detect_init() {
  [ -n "$INIT" ] && return 0
  case "${YB_TEST_INIT:-}" in
    systemd|openrc) INIT="$YB_TEST_INIT"; return 0 ;;
  esac
  if [ -f "$ROOT_PREFIX/etc/alpine-release" ] && [ -e "$ROOT_PREFIX/sbin/openrc-run" ]; then
    # /run/openrc/softlevel 存在才说明 OpenRC 真在跑（防容器里装了 openrc 包的假阳性）
    if [ -n "$ROOT_PREFIX" ] || [ -e /run/openrc/softlevel ]; then
      INIT="openrc"; return 0
    fi
  fi
  if [ -d "$ROOT_PREFIX/run/systemd/system" ] || { [ -z "$ROOT_PREFIX" ] && [ -d /run/systemd/system ]; }; then
    INIT="systemd"; return 0
  fi
  return 1
}

require_init() {
  detect_init || die "不支持的系统：需要 systemd（Debian/Ubuntu）或 OpenRC（Alpine），容器环境请用 docker 方案"
}

unit_path() {
  detect_init >/dev/null 2>&1 || true
  if [ "$INIT" = "openrc" ]; then printf '%s' "$UNIT_OPENRC"; else printf '%s' "$UNIT_SYSTEMD"; fi
}

# svc_action start|stop|restart|status|enable|disable|daemon-reload
svc_action() {
  detect_init >/dev/null 2>&1 || true
  if [ "$INIT" = "openrc" ]; then
    case "$1" in
      enable)  rc-update add "$SVC" default >/dev/null 2>&1 ;;
      disable) rc-update del "$SVC" default >/dev/null 2>&1 ;;
      daemon-reload) return 0 ;;
      restart) rc-service "$SVC" restart 2>/dev/null || rc-service "$SVC" start ;;
      *)       rc-service "$SVC" "$1" ;;
    esac
  else
    case "$1" in
      enable)  systemctl enable "$SVC.service" >/dev/null 2>&1 ;;
      disable) systemctl disable "$SVC.service" >/dev/null 2>&1 ;;
      daemon-reload) systemctl daemon-reload ;;
      *)       systemctl "$1" "$SVC.service" ;;
    esac
  fi
}

svc_is_active() {
  detect_init >/dev/null 2>&1 || true
  if [ "$INIT" = "openrc" ]; then
    rc-service "$SVC" status >/dev/null 2>&1
  else
    systemctl is-active --quiet "$SVC.service" 2>/dev/null
  fi
}

show_logs_tail() { # $1=行数，默认 20
  detect_init >/dev/null 2>&1 || true
  local n="${1:-20}"
  if [ "$INIT" = "openrc" ]; then
    [ -f "$LOG_FILE" ] && tail -n "$n" "$LOG_FILE" || say "(还没有日志文件 $LOG_FILE)"
  else
    journalctl -u "$SVC.service" -n "$n" --no-pager 2>/dev/null || true
  fi
}

show_logs_follow() {
  detect_init >/dev/null 2>&1 || true
  # Ctrl+C 只中断日志、返回菜单，不退出脚本：给脚本挂 INT trap 吞掉信号，
  # 前台的 tail/journalctl 仍是默认处置、收到 SIGINT 自己退出，函数随即返回。
  # （不能用 trap '' 忽略——忽略处置会被子进程继承，tail 就退不出来了。）
  # trap 只在看日志期间生效，出来后恢复默认。
  trap ':' INT
  if [ "$INIT" = "openrc" ]; then
    touch "$LOG_FILE" 2>/dev/null || true
    tail -n 20 -f "$LOG_FILE" || true
  else
    journalctl -u "$SVC.service" -f --no-pager || true
  fi
  trap - INT
}

log_hint() {
  detect_init >/dev/null 2>&1 || true
  if [ "$INIT" = "openrc" ]; then printf 'tail -f %s' "$LOG_FILE"
  else printf 'journalctl -u %s.service' "$SVC"; fi
}

pause_key() {
  printf '\n按回车返回菜单...'
  read -r _ || true
}

# ---- env 状态读写 ----
env_get() { # env_get KEY -> 值（无文件/无键时输出空）
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | head -n 1
}

load_state() {
  NAME=$(env_get YAMABIKO_NODE_NAME)
  PORT=$(env_get YAMABIKO_PORT)
  HOP=$(env_get YAMABIKO_HOP)
  SNI=$(env_get YAMABIKO_SNI)
  LOOK=$(env_get YAMABIKO_LOOK)
  WAN_IF=$(env_get YAMABIKO_WAN_IF)
  V4_EGRESS_IF=$(env_get YAMABIKO_V4_EGRESS_IF)
  PASSWORD=$(env_get TSUBASA_PASSWORD)
  FEC=$(env_get YAMABIKO_FEC);         [ -n "$FEC" ] || FEC="on"
  STREAMS=$(env_get YAMABIKO_STREAMS); [ -n "$STREAMS" ] || STREAMS="on"
  MULTI=$(env_get YAMABIKO_MULTI);     [ -n "$MULTI" ] || MULTI="on"
  CORE_VER=$(env_get YAMABIKO_CORE_VERSION)
  [ "$LOOK" = "off" ] && LOOK="obfs"
  return 0
}

is_installed() { [ -f "$ENV_FILE" ] && [ -x "$BIN" ]; }
has_node() { [ -f "$ENV_FILE" ]; }

random_node_name() { # 如 yb-3f9a1c
  printf 'yb-%s' "$(od -An -tx1 -N3 /dev/urandom | tr -d ' \n')"
}

fill_defaults() {
  [ -n "$NAME" ] || NAME=$(hostname -s 2>/dev/null || hostname)
  # 新节点默认随机高位端口（40000-59999），跳跃范围取同千位段；
  # 已装节点 env 里有旧值，不会被这里覆盖
  if [ -z "$PORT" ] && [ -z "$HOP" ]; then
    local n
    n=$(od -An -tu2 -N2 /dev/urandom | tr -d ' \n')
    PORT=$((40000 + n % 20000))
    HOP="$((PORT / 1000 * 1000))-$((PORT / 1000 * 1000 + 999))"
  fi
  [ -n "$PORT" ] || PORT=45300
  [ -n "$HOP" ] || HOP="45000-45999"
  [ -n "$SNI" ] || SNI="www.cloudflare.com"
  [ -n "$LOOK" ] || LOOK="quic"
  if [ -z "$WAN_IF" ]; then
    # v4 默认路由优先；v6-only 机没有 v4 默认路由，兜底查 v6（旧版只查 v4，
    # 纯 v6 机上取空、校验直接报错，Bero 实测）。WAN_IF 只用于跳跃 REDIRECT
    # 的 -i 匹配，v6 默认路由的网卡正是入站网卡
    WAN_IF=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [ -n "$WAN_IF" ] || WAN_IF=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
  fi
  if [ -z "$PASSWORD" ]; then
    PASSWORD=$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n')
  fi
}

# ---- 输入校验 ----
valid_port() { # 1-65535
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}
valid_hop() { # off 或 A-B 且 1<=A<=B<=65535
  [ "$1" = "off" ] && return 0
  local a="${1%%-*}" b="${1##*-}"
  [ "$a" != "$1" ] && valid_port "$a" && valid_port "$b" && [ "$a" -le "$b" ]
}
valid_name() { # 节点名进分享链接 # 后面，不许空白和 #
  [ -n "$1" ] && case "$1" in *[[:space:]#]*) return 1 ;; *) return 0 ;; esac
}
valid_sni() {
  case "$1" in ''|*[!A-Za-z0-9.-]*) return 1 ;; *) return 0 ;; esac
}
valid_password() { # 进 tsubasa:// 链接，不许空白和 URL 分隔符
  [ -n "$1" ] && case "$1" in *[[:space:]@/?#]*) return 1 ;; *) return 0 ;; esac
}

# ---- IPv4 出口检测 ----
# 核心 -gateway 只看 main 表的 v4 默认路由：纯 v6 机哪怕有 v6 默认路由，
# 找不到 main v4 默认就 fatal 退出、服务 5 秒一轮崩溃重启（Bero 实测：
# WARP 是 wg-quick 策略路由，v4 默认只在表 51820，main 表是空的）。
# 口径：main 有原生 v4 默认（双栈/内网 NAT 都算）直接用；main 没有但策略
# 路由表里有（WARP 这类），net.sh 镜像一条 default dev <出口> 进 main 表
# （签名 metric/proto 见全局定义，ExecStartPre 每次启动都补，重启不丢）；
# 两处都没有就是真没 v4 出口，创建时明确报错，不让服务进崩溃循环。
native_v4_default_dev() { # main 表原生 v4 默认的网卡（排除脚本自己的镜像）
  ip -4 route show table main 2>/dev/null | awk -v mp="proto $MIRROR_PROTO" -v mm="metric $MIRROR_METRIC" '
    $1 == "default" && !(index($0, mp) && index($0, mm)) {
      for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit } }'
}
policy_v4_default_dev() { # 策略路由表（非 main/local）里 v4 默认的网卡
  ip -4 route show table all 2>/dev/null | awk '
    $1 == "default" && $0 ~ / table / && $0 !~ / table (main|local)( |$)/ {
      for (i = 1; i <= NF; i++) if ($i == "dev") {
        if ($(i + 1) != "lo" && $(i + 1) != "tsub0") { print $(i + 1); exit } } }'
}
check_v4_egress() { # 成功时按需填 V4_EGRESS_IF；无 v4 出口报错返回 1
  V4_EGRESS_IF=""
  [ -n "$(native_v4_default_dev)" ] && return 0
  V4_EGRESS_IF=$(policy_v4_default_dev)
  [ -n "$V4_EGRESS_IF" ] && return 0
  err "没有 IPv4 出口：main 表无 v4 默认路由，策略路由里也没有。纯 v6 机核心 -gateway 找不到 v4 默认路由会直接退出、服务崩溃重启"
  err "请先给这台机配 WARP 等 v4 出口（wg-quick 策略路由即可，脚本会自动把默认路由镜像进 main 表），再创建节点"
  return 1
}

validate_state() {
  valid_name "$NAME"       || { err "节点名不对（不能为空、不能有空白或 #）: $NAME"; return 1; }
  valid_port "$PORT"       || { err "端口不对（1-65535）: $PORT"; return 1; }
  valid_hop "$HOP"         || { err "端口跳跃格式应为 45000-45999 或 off: $HOP"; return 1; }
  valid_sni "$SNI"         || { err "SNI 域名不对: $SNI"; return 1; }
  case "$LOOK" in quic|obfs) ;; *) err "伪装只能是 quic 或 obfs: $LOOK"; return 1 ;; esac
  valid_password "$PASSWORD" || { err "密钥不能为空、不能有空白或 @/?#"; return 1; }
  [ -n "$WAN_IF" ]         || { err "找不到默认路由网卡，用 --wan-if 指定"; return 1; }
  check_v4_egress || return 1
  return 0
}

# ---- 分享链接 ----
# ---- 出口地 SNI 自动探测 ----
# 创建新节点时按公网出口国家选当地常见大站域名作握手伪装 SNI，
# 不再提供手动配置（CLI --sni 保留作高级覆盖）。已有节点 env 里有 SNI 就不重测。
sni_for_country() { # $1=国家代码（ISO 3166-1 alpha-2）-> SNI 域名，未收录输出空
  case "$1" in
    US) echo "www.microsoft.com" ;;
    CA) echo "www.cbc.ca" ;;
    GB) echo "www.bbc.co.uk" ;;
    DE) echo "www.telekom.de" ;;
    FR) echo "www.orange.fr" ;;
    NL) echo "www.kpn.com" ;;
    CH) echo "www.swisscom.ch" ;;
    SE) echo "www.svt.se" ;;
    JP) echo "www.sony.co.jp" ;;
    HK) echo "www.mtr.com.hk" ;;
    TW) echo "www.cht.com.tw" ;;
    SG) echo "www.singtel.com" ;;
    KR) echo "www.naver.com" ;;
    AU) echo "www.telstra.com.au" ;;
    IN) echo "www.airtel.in" ;;
    BR) echo "www.globo.com" ;;
    *)  echo "" ;;
  esac
}

# detect_sni: SNI 已有值（env 沿用或 --sni 覆盖）直接跳过；
# 否则查出口国家选 SNI，探测失败静默留空，由 fill_defaults 兜底 www.cloudflare.com
detect_sni() {
  [ -n "$SNI" ] && return 0
  # 不指定地址族：v6-only 机走 ipapi.co 的 AAAA；ip-api.com 兜底是 v4-only，
  # 纯 v6 机上会超时失败并静默落到 fill_defaults 的 cloudflare 兜底，不阻塞
  progress "安装中: 探测出口地 ..."
  local cc=""
  cc=$(curl -fsS --max-time 5 https://ipapi.co/country/ 2>/dev/null | tr -d ' \r\n' || true)
  case "$cc" in [A-Z][A-Z]) ;; *) cc="" ;; esac
  if [ -z "$cc" ]; then
    cc=$(curl -fsS --max-time 5 'http://ip-api.com/json/?fields=countryCode' 2>/dev/null \
      | sed -n 's/.*"countryCode"[[:space:]]*:[[:space:]]*"\([A-Z][A-Z]\)".*/\1/p' | head -n 1 || true)
  fi
  [ -n "$cc" ] && SNI=$(sni_for_country "$cc")
  return 0
}

# 私网/保留 v4 判断：10/8、172.16/12、192.168/16、100.64/10（CGNAT）、
# 127/8、169.254/16、198.18/15（基准测试）、240/4。接口上只有这类地址
# 说明公网入口不在 v4（纯 v6 / WARP 出口 / 内网 NAT），不生成 v4 链接
is_private_v4() {
  local a b
  a="${1%%.*}"; b="${1#*.}"; b="${b%%.*}"
  case "$a" in ''|*[!0-9]*) return 0 ;; esac
  case "$b" in ''|*[!0-9]*) b=0 ;; esac
  case "$a" in
    10|127) return 0 ;;
    172) [ "$b" -ge 16 ] && [ "$b" -le 31 ] && return 0 ;;
    192) [ "$b" = "168" ] && return 0 ;;
    100) [ "$b" -ge 64 ] && [ "$b" -le 127 ] && return 0 ;;
    169) [ "$b" = "254" ] && return 0 ;;
    198) { [ "$b" = "18" ] || [ "$b" = "19" ]; } && return 0 ;;
    240|241|242|243|244|245|246|247|248|249|250|251|252|253|254|255) return 0 ;;
    0) return 0 ;;
  esac
  return 1
}

# 入站公网 v4：读网卡 global 地址、滤掉私网段，优先 WAN 网卡。
# 不用 curl 探出口 IP——WARP/NAT 出口的公网 IP 不是入站地址，
# 拿它拼链接是假链接（纯 v6+WARP、内网 v4 机都中招）。
# 1:1 NAT 映射公网 IP 但接口是私网地址的机器（如 OCI）按此口径也只出
# IPv6 一条；接口真有公网 v4 才出双链接
inbound_public_v4() {
  local dev addr first=""
  while read -r dev addr; do
    is_private_v4 "$addr" && continue
    [ "$dev" = "tsub0" ] && continue
    if [ "$dev" = "$WAN_IF" ]; then printf '%s' "$addr"; return 0; fi
    [ -n "$first" ] || first="$addr"
  done <<EOF_ADDRS
$(ip -4 addr show scope global 2>/dev/null | awk '
    /^[0-9]+:/ { dev = $2; sub(/:$/, "", dev) }
    /inet / { a = $2; sub(/\/.*/, "", a); print dev, a }')
EOF_ADDRS
  printf '%s' "$first"
}

public_ip() { # $1 = 6（v4 链接地址走 inbound_public_v4，不探出口）
  local ip="" url
  # 注意: api.ipify.org 只有 A 记录，curl -6 打它必失败（旧版探不到公网 v6 的根因）；
  # v6 必须用 api6.ipify.org 等双栈/v6 接口。逐个试，拿到合法地址才算数
  if [ "$1" = "6" ]; then
    # 没有 v6 路由就别逐个 curl -6 白等超时，直接落到下面读网卡地址的兜底
    if ip -6 route get 2606:4700:4700::1111 >/dev/null 2>&1; then
    for url in https://api6.ipify.org https://ipv6.icanhazip.com https://ifconfig.co/ip; do
      ip=$(curl -6 -fsS --max-time 5 "$url" 2>/dev/null | tr -d ' \r\n' || true)
      case "$ip" in *:*:*) printf '%s' "$ip"; return 0 ;; esac
      ip=""
    done
    fi
    # 接口全挂时兜底读本机网卡 global v6（排除 ULA fd09::/链路本地，优先 WAN 网卡）
    ip=$(ip -6 addr show scope global 2>/dev/null | awk -v wan="$WAN_IF" '
      /^[0-9]+:/ { dev=$2; sub(/:$/, "", dev) }
      /inet6 / { a=$2; sub(/\/.*/, "", a)
        if (a ~ /^(fe80|fd09|fc|fd)/) next
        if (dev == wan) { print a; found = 1; exit }
        if (first == "") first = a }
      END { if (!found && first != "") print first }' || true)
    printf '%s' "$ip"
    return 0
  fi
  inbound_public_v4
}

make_link() { # $1 = IP（v6 自动加方括号，节点名加 -V6 后缀区分）
  local ip="$1" q host frag="$NAME"
  # obfs 模式链接写 obfs=tls：yamabiko 解析器只认 obfs=tls|none，且
  # obfs=none 表示不开混淆；tls 表示开混淆，前缀两端可不一致、互认解码
  # （服务端 -obfs-prefix none 照常）。旧版误写 obfs=quic 会被直接拒绝
  if [ "$LOOK" = "quic" ] && [ -n "$SNI" ]; then q="look=quic&sni=$SNI"; else q="obfs=tls"; fi
  if [ -n "$HOP" ] && [ "$HOP" != "off" ]; then q="$q&hop=$HOP"; fi
  # -V6 是纯 ASCII 后缀，直接拼在原名后，不影响名字里已有的特殊字符
  case "$ip" in *:*) host="[$ip]"; frag="$NAME-V6" ;; *) host="$ip" ;; esac
  printf 'tsubasa://%s@%s:%s?%s#%s\n' "$PASSWORD" "$host" "$PORT" "$q" "$frag"
}

# 列表模式展示：每个节点一行「序号. 节点名  UDP 端口」，下面 IPv4/IPv6 链接各一行。
# 当前一台机只有一个节点，列表就一项；以后真做多节点时在这里逐个节点追加即可。
print_link() { # $1 = 4|6|both，默认 4
  load_state; fill_defaults
  [ -n "$(env_get TSUBASA_PASSWORD)" ] || die "还没有节点，先敲 yb 在菜单 [1] 创建"
  local fam="${1:-4}" ip4="" ip6=""
  printf '1. %s  UDP %s\n' "$NAME" "$PORT"
  # 最终口径：只有接口有公网 v4 才出 v4+v6 双链接；没有公网 v4
  # （纯 v6、WARP 出口、内网/NAT v4）一律只出 IPv6 一条，
  # 不打印私网地址或出口 IP 拼的假 v4 链接，也不留 v4 占位行
  [ "$fam" = "6" ] || ip4=$(inbound_public_v4)
  [ "$fam" = "4" ] || ip6=$(public_ip 6)
  if [ -z "$ip4" ] && [ "$fam" != "6" ] && [ -z "$ip6" ]; then
    ip6=$(public_ip 6)
  fi
  [ -n "$ip4" ] && printf '   IPv4: %s\n' "$(make_link "$ip4")"
  [ -n "$ip6" ] && printf '   IPv6: %s\n' "$(make_link "$ip6")"
  if [ -z "$ip4" ] && [ -z "$ip6" ]; then
    warn "   （没探到公网 IPv4/IPv6，链接生成不了，检查网卡地址）"
  fi
}

# ---- 官方核心下载（AFK-in-RL/tsubasa 最新 Release） ----
detect_arch() {
  case "$(uname -m)" in
    x86_64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) return 1 ;;
  esac
}

latest_tag() { # 查官方最新 release 的 tag，如 v310.29
  # 不走 api.github.com：未认证额度 60 次/小时按出口 IP 算，WARP 等共享
  # 出口额度常被别人打满报 403。releases/latest 跳转的 Location 带 tag，
  # 不占 API 额度，下载本来也走 github.com
  curl -fsSI --retry 3 --connect-timeout 15 \
    "https://github.com/$UPSTREAM_REPO/releases/latest" 2>/dev/null \
    | tr -d '\r' \
    | sed -n 's#^[Ll]ocation:.*/releases/tag/\([^[:space:]]*\).*#\1#p' | head -n 1
}

# core_generation TAG -> 代际号（第一段向下取整到十位：300/301 同代，
# 310 新一代；官方口径第一段按 10 跳变才换线缆协议）。认不出的 tag
# （如 1.0.0-rc.3）输出空，按跨代处理、宁可多警告一次
core_generation() {
  local v="${1#v}" major
  major="${v%%.*}"
  case "$major" in ''|*[!0-9]*) return 0 ;; esac
  [ "$major" -ge 100 ] || return 0
  printf '%s' "$((major / 10 * 10))"
}

# confirm_generation_jump OLD NEW -> 跨代升级前警告确认；同代/新装直接放行。
# 跨代后旧 yamabiko 客户端连不上（日志会写明代际不符），必须两端一起升；
# 分享链接不变、不用重新导入。终端里要用户确认；非终端（自动化）只警告
# 不阻塞，避免 curl|bash 时 read 吞掉脚本输入
confirm_generation_jump() {
  local old="$1" new="$2" og ng ans
  [ -n "$old" ] || return 0
  [ "$old" = "$new" ] && return 0
  og=$(core_generation "$old"); ng=$(core_generation "$new")
  [ -n "$og" ] && [ "$og" = "$ng" ] && return 0
  progress_clear
  warn "注意: 这是跨代升级（$old -> $new），线缆协议换代，两端必须一起升"
  warn "升级后旧版 yamabiko 客户端将连不上本节点；请先把客户端升到 $new 同代版本"
  warn "分享链接不变（密钥/端口/伪装都不变），客户端升完用原链接即可"
  if [ -t 0 ]; then
    printf '确认跨代升级吗 [y/N]: '
    read -r ans || ans=""
    case "$ans" in y|Y|yes|YES) return 0 ;; *) say "已取消，未动现有节点"; return 1 ;; esac
  fi
  warn "非终端运行，未做确认，继续升级"
  return 0
}

# download_core TAG -> 把官方 tsubasa-tun 装到 $BIN（旧版备份 $BIN.bak），更新 CORE_VER
download_core() {
  local tag="$1" ver arch archive sums tmp base
  ver="${tag#v}"
  arch=$(detect_arch) || { err "不支持的架构: $(uname -m)"; return 1; }
  archive="tsubasa-$ver-linux-$arch.tar.gz"
  sums="SHA256SUMS-$ver"
  base="https://github.com/$UPSTREAM_REPO/releases/download/$tag"
  tmp=$(mktemp -d) || return 1
  progress "安装中: 下载核心 $tag ..."
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp/$archive" "$base/$archive"; then
    err "下载失败: $base/$archive"; rm -rf "$tmp"; return 1
  fi
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp/$sums" "$base/$sums"; then
    err "下载官方校验文件失败: $base/$sums"; rm -rf "$tmp"; return 1
  fi
  progress "安装中: 校验核心 sha256 ..."
  # 只抽本压缩包那一行校验：整表校验要 --ignore-missing 跳过没下载的文件，
  # 那是 GNU coreutils 专有选项，Alpine 的 BusyBox sha256sum 不认会直接报错
  # （旧版还把 stderr 吞了，误报成哈希不一致）。单行喂 -c - 两边都认
  local sum_line sum_out
  sum_line=$(awk -v f="$archive" '$2 == f || $2 == "*" f { print; exit }' "$tmp/$sums")
  if [ -z "$sum_line" ]; then
    err "官方 $sums 里没有 $archive 的校验行，已中止"; rm -rf "$tmp"; return 1
  fi
  if ! sum_out=$(cd "$tmp" && printf '%s\n' "$sum_line" | sha256sum -c - 2>&1); then
    err "sha256 校验失败，已中止。sha256sum 输出: $sum_out"
    case "$sum_out" in
      *FAILED*) err "哈希与官方 $sums 不一致，下载可能不完整，重跑一次试试" ;;
      *) err "校验工具本身报错（不是哈希不一致），把上面这行发出来看看" ;;
    esac
    rm -rf "$tmp"; return 1
  fi
  if ! tar -xzf "$tmp/$archive" -C "$tmp"; then
    err "解压失败: $archive"; rm -rf "$tmp"; return 1
  fi
  local src
  src=$(find "$tmp" -type f -name tsubasa-tun | head -n 1)
  if [ -z "$src" ]; then
    err "压缩包里没找到 tsubasa-tun"; rm -rf "$tmp"; return 1
  fi
  mkdir -p "$(dirname "$BIN")"
  [ -f "$BIN" ] && cp -a "$BIN" "$BIN.bak"
  install -m 0755 "$src" "$BIN.new" && mv -f "$BIN.new" "$BIN" || {
    err "安装二进制失败"; rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
  CORE_VER="$tag"
  return 0
}

# ---- 写配置并（重）启服务：安装与菜单修改共用 ----
build_flags() {
  # 不加 -cc：310 起 -cc 稀疏流量压断隧道的问题已修，但仍是 EXPERIMENTAL、
  # 须两端一致，且 -multi 服务端不 pace 发给客户端的流量（官方 -h 明说），
  # 本脚本默认 multi 开着，服务端加 -cc 基本是摆设。客户端想试在 yamabiko
  # 配置里开 [cc] enabled 即可，不用动服务端
  local f="-mode server -listen :$PORT -tun-addr $TUN_ADDR -gateway"
  [ "$MULTI" = "on" ] && f="$f -multi"
  [ "$STREAMS" = "on" ] && f="$f -streams"
  [ "$FEC" = "on" ] && f="$f -fec"
  if [ "$LOOK" = "quic" ]; then f="$f -look quic -look-site $SNI:443"; else f="$f -obfs -obfs-prefix none"; fi
  printf '%s' "$f"
}

write_env() {
  mkdir -p "$ENV_DIR"
  ( umask 077; cat > "$ENV_FILE" <<EOF
TSUBASA_PASSWORD=$PASSWORD
TSUBASA_FLAGS=$(build_flags)
YAMABIKO_PORT=$PORT
YAMABIKO_HOP=$HOP
YAMABIKO_SNI=$SNI
YAMABIKO_LOOK=$LOOK
YAMABIKO_WAN_IF=$WAN_IF
YAMABIKO_V4_EGRESS_IF=$V4_EGRESS_IF
YAMABIKO_NODE_NAME=$NAME
YAMABIKO_FEC=$FEC
YAMABIKO_STREAMS=$STREAMS
YAMABIKO_MULTI=$MULTI
YAMABIKO_CORE_VERSION=$CORE_VER
EOF
  ) || return 1
  chmod 600 "$ENV_FILE"
}

write_netsh() {
  local hopt=""
  [ "$HOP" = "off" ] || hopt="${HOP/-/:}"
  mkdir -p "$(dirname "$NETSH")"
  cat > "$NETSH" <<EOF || return 1
#!/bin/sh
# tsubasa-net: v4 出口镜像路由 + 端口跳跃重定向 + tsub0 FORWARD 放行
# （幂等；由 yamabiko-node-install.sh 生成，systemd ExecStartPre / OpenRC
# start_pre 每次启动都跑，重启后镜像路由自动补回）
# 跳跃 REDIRECT v4/v6 对称下：客户端带 hop 连跳跃端口，两族都要转发到监听端口，
# 缺 v6 规则时 v6 入站无人转发、回 ICMPv6 port unreachable。内层 v6 转发/masquerade 由核心 gateway 自己下 ip6tables 规则
PORT=$PORT
HOP="$hopt"
WAN_IF="$WAN_IF"
MIRROR_METRIC=$MIRROR_METRIC
MIRROR_PROTO=$MIRROR_PROTO
fail=0
# ---- v4 出口镜像 ----
# 核心 -gateway 只看 main 表 v4 默认路由。main 有原生默认（双栈/内网 NAT）
# 直接用并清掉旧镜像；main 没有但策略路由表有（纯 v6 + WARP wg-quick 表
# 51820 这类），镜像一条 default dev <出口> 进 main（签名 metric/proto，
# 高 metric 不抢原生默认），v4 出口走 WARP、入站走 v6；两处都没有说明
# 真没 v4 出口，明确报错退出，不让核心 fatal 进崩溃重启循环
mirror_devs() {
  ip -4 route show table main 2>/dev/null | awk -v mp="proto \$MIRROR_PROTO" -v mm="metric \$MIRROR_METRIC" '
    \$1 == "default" && index(\$0, mp) && index(\$0, mm) {
      for (i = 1; i <= NF; i++) if (\$i == "dev") print \$(i + 1) }'
}
native_dev=\$(ip -4 route show table main 2>/dev/null | awk -v mp="proto \$MIRROR_PROTO" -v mm="metric \$MIRROR_METRIC" '
  \$1 == "default" && !(index(\$0, mp) && index(\$0, mm)) {
    for (i = 1; i <= NF; i++) if (\$i == "dev") { print \$(i + 1); exit } }')
if [ -n "\$native_dev" ]; then
  for d in \$(mirror_devs); do
    ip route del default dev "\$d" table main metric "\$MIRROR_METRIC" proto "\$MIRROR_PROTO" 2>/dev/null || true
  done
else
  policy_dev=\$(ip -4 route show table all 2>/dev/null | awk '
    \$1 == "default" && \$0 ~ / table / && \$0 !~ / table (main|local)( |\$)/ {
      for (i = 1; i <= NF; i++) if (\$i == "dev") {
        if (\$(i + 1) != "lo" && \$(i + 1) != "tsub0") { print \$(i + 1); exit } } }')
  if [ -z "\$policy_dev" ]; then
    echo "tsubasa-net: 没有 IPv4 出口（main 表和策略路由均无 v4 默认路由），核心 -gateway 无法启动；纯 v6 机请先配 WARP 等 v4 出口再启动节点" >&2
    exit 1
  fi
  # 清指向其他网卡的旧镜像（出口网卡换名/换隧道时不留僵尸默认）
  for d in \$(mirror_devs); do
    [ "\$d" = "\$policy_dev" ] || ip route del default dev "\$d" table main metric "\$MIRROR_METRIC" proto "\$MIRROR_PROTO" 2>/dev/null || true
  done
  if ! mirror_devs | grep -qx "\$policy_dev"; then
    ip route add default dev "\$policy_dev" table main metric "\$MIRROR_METRIC" proto "\$MIRROR_PROTO" \
      || { echo "tsubasa-net: 镜像 v4 默认路由进 main 表失败（dev \$policy_dev）" >&2; exit 1; }
    echo "tsubasa-net: 已镜像策略路由 v4 默认进 main 表（dev \$policy_dev，v4 出口走该隧道）" >&2
  fi
fi
# 走到这里必有 v4 出口（原生或镜像），v4 规则写失败按阻塞处理，
# 保证缺 xt_REDIRECT 等模块能被明确报出来
HAVE_V4=1
if [ -n "\$HOP" ]; then
  iptables -t nat -C PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null \\
    || iptables -t nat -A PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT"
  # 回读校验：精简内核/容器可能缺 xt_REDIRECT、multiport 模块，规则会静默写不进去
  iptables -t nat -C PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null \\
    || { echo "tsubasa-net: 端口跳跃 REDIRECT 规则写入失败（内核可能缺 xt_REDIRECT/multiport 模块）" >&2; [ "\$HAVE_V4" = "1" ] && fail=1; }
  # IPv6 跳跃与 v4 对称。ip6tables 不可用/写不进去只警告不阻塞：v4 节点照常能用，
  # 只是 v6 跳跃不可用（v6 直连监听端口不受影响）
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -t nat -C PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null \\
      || ip6tables -t nat -A PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null
    ip6tables -t nat -C PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null \\
      || echo "tsubasa-net: 警告 IPv6 端口跳跃 REDIRECT 规则写入失败（内核可能缺 ip6 nat/REDIRECT 模块），v6 跳跃不可用、v4 不受影响" >&2
  else
    echo "tsubasa-net: 警告 未找到 ip6tables，IPv6 端口跳跃未启用（v4 不受影响）" >&2
  fi
fi
iptables -C FORWARD -i tsub0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i tsub0 -j ACCEPT
iptables -C FORWARD -o tsub0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -o tsub0 -j ACCEPT
iptables -C FORWARD -i tsub0 -j ACCEPT 2>/dev/null \\
  || { echo "tsubasa-net: FORWARD 放行规则写入失败" >&2; [ "\$HAVE_V4" = "1" ] && fail=1; }
exit \$fail
EOF
  chmod 755 "$NETSH"
}

write_unit() {
  detect_init >/dev/null 2>&1 || true
  local unit; unit=$(unit_path)
  mkdir -p "$(dirname "$unit")"
  if [ "$INIT" = "openrc" ]; then
    mkdir -p "$(dirname "$LOG_FILE")"
    cat > "$unit" <<EOF || return 1
#!/sbin/openrc-run
# tsubasa TUN VPN (Yamabiko node $NAME) — 由 yamabiko-node-install.sh 生成
description="tsubasa TUN VPN (Yamabiko node $NAME)"
supervisor="supervise-daemon"
respawn_delay=5
output_log="$LOG_FILE"
error_log="$LOG_FILE"
command="/bin/sh"
command_args="-c 'set -a; . $ENV_FILE; exec $BIN \\\$TSUBASA_FLAGS'"

depend() {
	need net
	after firewall
}

start_pre() {
	$NETSH
}
EOF
    chmod 755 "$unit"
    return 0
  fi
  cat > "$unit" <<EOF || return 1
[Unit]
Description=tsubasa TUN VPN (Yamabiko node $NAME)
Documentation=https://github.com/AFK-in-RL/tsubasa
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
EnvironmentFile=$ENV_FILE
ExecStartPre=$NETSH
ExecStart=$BIN \$TSUBASA_FLAGS
Restart=on-failure
RestartSec=5s
KillSignal=SIGTERM
TimeoutStopSec=20s
LimitNOFILE=1048576
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW
DeviceAllow=/dev/net/tun rw
NoNewPrivileges=yes
ProtectHome=yes
ProtectControlGroups=yes
RestrictNamespaces=yes
LockPersonality=yes

[Install]
WantedBy=multi-user.target
EOF
}

ufw_allow() {
  command -v ufw >/dev/null 2>&1 || return 0
  ufw status 2>/dev/null | grep -q "Status: active" || return 0
  say "== ufw 已启用，放行 UDP $PORT / $HOP"
  ufw allow "$PORT/udp" >/dev/null 2>&1 || true
  [ "$HOP" = "off" ] || ufw allow "${HOP/-/:}/udp" >/dev/null 2>&1 || true
}

wait_service() { # 等服务 active 且 tsub0 出现，最多约 15 秒
  local i
  for i in $(seq 1 30); do
    if svc_is_active && ip link show tsub0 >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

# apply_config: 按当前全局状态写 env/netsh/unit 并重启验证；失败返回非 0（不退出）
apply_config() {
  validate_state || return 1
  write_env && write_netsh && write_unit || return 1
  svc_action daemon-reload || return 1
  svc_action enable || true
  progress "安装中: 启动服务 ..."
  svc_action restart || return 1
  if ! wait_service; then
    err "服务没起来，最近日志:"
    show_logs_tail >&2
    return 1
  fi
  ufw_allow
  progress_clear
  return 0
}

# 带回滚地应用修改：先备份 env/netsh/unit，失败自动还原旧配置并重启
apply_with_rollback() {
  local bak
  bak=$(mktemp -d) || return 1
  [ -f "$ENV_FILE" ] && cp -a "$ENV_FILE" "$bak/tun.env"
  [ -f "$NETSH" ] && cp -a "$NETSH" "$bak/tsubasa-net.sh"
  local unit; unit=$(unit_path)
  [ -f "$unit" ] && cp -a "$unit" "$bak/unit"
  if apply_config; then
    rm -rf "$bak"; return 0
  fi
  progress_clear
  warn "新配置没跑起来，正在还原旧配置..."
  [ -f "$bak/tun.env" ] && cp -a "$bak/tun.env" "$ENV_FILE"
  [ -f "$bak/tsubasa-net.sh" ] && cp -a "$bak/tsubasa-net.sh" "$NETSH"
  [ -f "$bak/unit" ] && cp -a "$bak/unit" "$unit"
  rm -rf "$bak"
  load_state
  svc_action daemon-reload 2>/dev/null || true
  svc_action restart 2>/dev/null || true
  if wait_service; then warn "已还原旧配置，服务恢复运行"; else err "旧配置也没恢复，请看日志: $(log_hint)"; fi
  return 1
}

# ---- 快捷命令 yb ----
install_shortcut() {
  mkdir -p "$(dirname "$YB_BIN")"
  if [ -f "$0" ] && [ "$(readlink -f "$0" 2>/dev/null || echo "$0")" != "$(readlink -f "$YB_BIN" 2>/dev/null || echo "$YB_BIN")" ]; then
    install -m 0755 "$0" "$YB_BIN" 2>/dev/null && return 0
  fi
  # curl | bash 方式运行、拿不到自身文件时，从仓库 raw 拉一份
  if [ ! -x "$YB_BIN" ]; then
    curl -fsSL --retry 3 --connect-timeout 15 -o "$YB_BIN.tmp" "$SELF_RAW_URL" 2>/dev/null \
      && head -n 1 "$YB_BIN.tmp" | grep -q '^#!' \
      && chmod 755 "$YB_BIN.tmp" && mv -f "$YB_BIN.tmp" "$YB_BIN" && return 0
    rm -f "$YB_BIN.tmp"
  fi
  return 0
}

# ---- 一键安装（curl | bash 无参数）：只装脚本 + yb 快捷命令，不自动创建节点，
# 核心也等菜单 [1] 创建节点时再下。装完自动打开菜单 ----
bootstrap_install() {
  QUIET=1
  progress "安装中: 检查系统 ..."
  as_root
  require_init
  detect_arch >/dev/null || die "不支持的架构: $(uname -m)"
  ensure_deps || die "依赖安装失败"
  progress "安装中: 安装 yb 快捷命令 ..."
  install_shortcut
  [ -x "$YB_BIN" ] || die "快捷命令 yb 安装失败"
  progress_clear
  QUIET=0
  open_menu
}

# 打开菜单：终端里直接进；curl | bash 时 stdin 是管道，改从 /dev/tty 读键盘输入。
# 没有可用 tty（纯自动化环境）时只留一行提示，不挂住
open_menu() {
  if [ -t 0 ] && [ -t 1 ]; then
    main_menu
  elif (exec 3<>/dev/tty) 2>/dev/null; then
    main_menu </dev/tty >/dev/tty 2>/dev/tty
  else
    say "已安装，敲 yb 进菜单管理节点"
  fi
}

# ---- 安装（CLI 与菜单向导共用；CLI 覆盖值在调用前已塞进全局变量） ----
ensure_deps() {
  detect_init >/dev/null 2>&1 || true
  local need=()
  command -v curl >/dev/null 2>&1 || need+=(curl ca-certificates)
  command -v iptables >/dev/null 2>&1 || need+=(iptables)
  # 核心 gateway 给内层 v6 做 masquerade 要用 ip6tables（与 iptables 同包）
  command -v ip6tables >/dev/null 2>&1 || need+=(iptables)
  command -v ip >/dev/null 2>&1 || need+=(iproute2)
  # Alpine 的 BusyBox ip 能骗过上一行，但功能残缺（scope 等参数不全）且没有 ss；
  # ss 缺失就补 iproute2，保证 ip 是完整版
  command -v ss >/dev/null 2>&1 || need+=(iproute2)
  command -v tar >/dev/null 2>&1 || need+=(tar)
  # Alpine 上脚本自身靠 bash 跑（默认只有 ash），顺带保证 bash 在
  if [ "$INIT" = "openrc" ] && ! command -v bash >/dev/null 2>&1; then need+=(bash); fi
  if [ "${#need[@]}" -gt 0 ]; then
    progress "安装中: 安装依赖 ${need[*]} ..."
    if [ "$INIT" = "openrc" ]; then
      if [ "$QUIET" = "1" ]; then
        apk add --no-cache -q "${need[@]}" >/dev/null 2>&1 || return 1
      else
        apk add --no-cache "${need[@]}" || return 1
      fi
    elif [ "$QUIET" = "1" ]; then
      apt-get update -qq >/dev/null 2>&1 || return 1
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}" >/dev/null 2>&1 || return 1
    else
      apt-get update -qq || return 1
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}" || return 1
    fi
  fi
  return 0
}

# do_install: 创建/重装节点。已装值作默认、显式给的覆盖；下官方最新核心后 apply。
# 除一行动态进度外静默（QUIET），失败才 err 出声；成功后的分享链接由调用方打印
do_install() {
  QUIET=1
  progress "安装中: 检查系统 ..."
  as_root
  require_init
  detect_arch >/dev/null || die "不支持的架构: $(uname -m)"
  ensure_deps || die "依赖安装失败"

  # 全局变量里已有 CLI/向导给的值；空的先用已装值补，再用默认值补
  local keep_name="$NAME" keep_port="$PORT" keep_hop="$HOP" keep_sni="$SNI" \
        keep_look="$LOOK" keep_pw="$PASSWORD" keep_wan="$WAN_IF"
  load_state
  [ -n "$keep_name" ] && NAME="$keep_name"
  [ -n "$keep_port" ] && PORT="$keep_port"
  [ -n "$keep_hop" ] && HOP="$keep_hop"
  [ -n "$keep_sni" ] && SNI="$keep_sni"
  [ -n "$keep_look" ] && LOOK="$keep_look"
  [ -n "$keep_pw" ] && PASSWORD="$keep_pw"
  [ -n "$keep_wan" ] && WAN_IF="$keep_wan"
  [ "$LOOK" = "off" ] && LOOK="obfs"
  detect_sni
  fill_defaults
  validate_state || die "参数校验没过，见上"

  local tag
  progress "安装中: 查询官方最新版 ..."
  tag=$(latest_tag)
  [ -n "$tag" ] || die "查不到官方最新版（连不上 GitHub），稍后再试"
  # 重装已有节点且官方已换代时先确认（新装 CORE_VER 为空直接放行）；
  # QUIET 会吞 warn，确认期间临时关掉，取消则整单中止、不动现有节点
  QUIET=0
  confirm_generation_jump "$CORE_VER" "$tag" || die "已取消跨代升级"
  QUIET=1
  download_core "$tag" || die "核心下载/校验失败，见上"

  apply_with_rollback || die "服务启动失败，见上日志"
  install_shortcut
  progress_clear
  QUIET=0
}

# 服务运行时长（拿不到就输出空，概览里省略该行）
svc_uptime() {
  detect_init >/dev/null 2>&1 || true
  local pid=""
  if [ "$INIT" = "openrc" ]; then
    pid=$(pgrep -f "$BIN" 2>/dev/null | head -n 1)
  else
    pid=$(systemctl show "$SVC.service" -p MainPID --value 2>/dev/null)
  fi
  case "$pid" in ''|0|*[!0-9]*) return 0 ;; esac
  ps -o etime= -p "$pid" 2>/dev/null | tr -d ' '
}

# 运行状态概览：只提炼主要信息，不刷 systemctl status 全量输出
do_status() {
  as_root
  if ! has_node; then
    printf ' 节点: %s●%s 未创建（选 [1] 创建节点）\n' "$C_ERR" "$C_RST"
    return 0
  fi
  load_state; fill_defaults
  local state up addr listen=""
  if svc_is_active; then state="${C_OK}●${C_RST} 运行中"; else state="${C_ERR}○${C_RST} 已停止"; fi
  up=$(svc_uptime)
  addr=$(ip -4 addr show tsub0 2>/dev/null | awk '/inet /{print $2; exit}')
  local addr6
  addr6=$(ip -6 addr show tsub0 2>/dev/null | awk '/inet6 / && $2 !~ /^fe80/{print $2; exit}')
  [ -n "$addr6" ] && addr="${addr:-无} / $addr6"
  if command -v ss >/dev/null 2>&1; then
    if ss -uln 2>/dev/null | grep -q "[:.]$PORT[[:space:]]"; then
      listen="（已监听）"
    else
      listen="（未监听）"
    fi
  fi
  printf ' 服务: %s\n' "$state"
  [ -n "$up" ] && printf ' 运行时长: %s\n' "$up"
  printf ' 节点: %s\n' "${NAME:-?}"
  printf ' 监听: UDP %s%s\n' "${PORT:-?}" "$listen"
  printf ' 跳跃: %s\n' "${HOP:-off}"
  printf ' tsub0: %s\n' "${addr:-无}"
  printf ' 核心: %s\n' "${CORE_VER:-未知}"
  say " 最近日志:"
  show_logs_tail 5
  print_link both
  return 0
}

# ---- 卸载 ----
do_uninstall() { # $1=confirm 时先二次确认（菜单用）；CLI 直接卸（与原版一致）
  as_root
  if [ "${1:-}" = "confirm" ]; then
    local ans
    printf '确定卸载 tsubasa 节点吗？配置、密钥、快捷命令 yb 都会删掉 [y/N]: '
    read -r ans || ans=""
    case "$ans" in y|Y|yes|YES) ;; *) say "已取消"; return 0 ;; esac
  fi
  load_state
  svc_action stop 2>/dev/null || true
  svc_action disable 2>/dev/null || true
  if [ -n "$PORT" ] && [ -n "$WAN_IF" ] && [ -n "$HOP" ] && [ "$HOP" != "off" ]; then
    iptables -t nat -D PREROUTING -i "$WAN_IF" -p udp -m multiport \
      --dports "${HOP/-/:}" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
    if command -v ip6tables >/dev/null 2>&1; then
      ip6tables -t nat -D PREROUTING -i "$WAN_IF" -p udp -m multiport \
        --dports "${HOP/-/:}" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
    fi
  fi
  iptables -D FORWARD -i tsub0 -j ACCEPT 2>/dev/null || true
  iptables -D FORWARD -o tsub0 -j ACCEPT 2>/dev/null || true
  # 清脚本镜像进 main 表的 v4 默认路由（纯 v6+WARP 机，签名 metric/proto；
  # env 里记的出口网卡可能已换名，按签名扫 main 表删干净）
  if command -v ip >/dev/null 2>&1; then
    ip -4 route show table main 2>/dev/null | awk -v mp="proto $MIRROR_PROTO" -v mm="metric $MIRROR_METRIC" '
      $1 == "default" && index($0, mp) && index($0, mm) {
        for (i = 1; i <= NF; i++) if ($i == "dev") print $(i + 1) }' \
    | while read -r d; do
        [ -n "$d" ] && ip route del default dev "$d" table main \
          metric "$MIRROR_METRIC" proto "$MIRROR_PROTO" 2>/dev/null || true
      done
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    [ -n "$PORT" ] && ufw delete allow "$PORT/udp" >/dev/null 2>&1 || true
    if [ -n "$HOP" ] && [ "$HOP" != "off" ]; then
      ufw delete allow "${HOP/-/:}/udp" >/dev/null 2>&1 || true
    fi
  fi
  rm -f "$(unit_path)" "$NETSH" "$BIN" "$BIN.bak" "$YB_BIN" "$LOG_FILE"
  rm -rf "$ENV_DIR"
  svc_action daemon-reload 2>/dev/null || true
  ok "== 已卸载 tsubasa-tun（含防火墙放行与快捷命令 yb）"
}

# ---- 更新核心 / 更新脚本 ----
do_update_core() {
  as_root
  is_installed || { warn "还没创建节点，先选 [1] 创建节点"; return 1; }
  load_state
  local tag
  tag=$(latest_tag)
  [ -n "$tag" ] || { err "查不到官方最新版（连不上 GitHub）"; return 1; }
  say "当前核心: ${CORE_VER:-未知}   官方最新: $tag"
  if [ "$tag" = "$CORE_VER" ]; then
    local ans
    printf '已经是最新版，还要重装一遍吗 [y/N]: '
    read -r ans || ans=""
    case "$ans" in y|Y) ;; *) say "已取消"; return 0 ;; esac
  fi
  confirm_generation_jump "$CORE_VER" "$tag" || return 0
  download_core "$tag" || return 1
  if apply_with_rollback; then
    # apply 里已重启过一次，但真机实测更新后客户端仍连不上、手动再重启才好：
    # 核心替换完成后明确再重启一次并验证，确保新二进制干净接管监听与会话。
    # （节点未创建时上面 is_installed 已拦下，不会走到这里；OpenRC 走 svc_action 同理。）
    progress "更新中: 重启服务 ..."
    if svc_action restart && wait_service; then
      progress_clear
      ok "== 核心已更新到 $CORE_VER，服务已重启，运行正常"
      warn "提醒: yamabiko 客户端须同代版本（$CORE_VER 一代）才能连，旧客户端连不上属正常；分享链接不用换"
    else
      progress_clear
      err "核心已更新到 $CORE_VER，但重启后服务异常，请手动重启或看日志: $(log_hint)"
      show_logs_tail >&2
      return 1
    fi
  else
    warn "新核心没跑起来，尝试回滚旧二进制..."
    if [ -f "$BIN.bak" ]; then
      cp -a "$BIN.bak" "$BIN"
      svc_action restart 2>/dev/null || true
      wait_service && warn "已回滚旧核心" || err "回滚后服务仍异常，请看日志"
    fi
    return 1
  fi
}

do_update_script() {
  as_root
  local tmp
  tmp=$(mktemp) || return 1
  progress "更新中: 下载最新脚本 ..."
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp" "$SELF_RAW_URL"; then
    err "下载失败: $SELF_RAW_URL"; rm -f "$tmp"; return 1
  fi
  if ! head -n 1 "$tmp" | grep -q '^#!' || ! bash -n "$tmp" 2>/dev/null; then
    err "下下来的脚本语法不对，已中止（未替换）"; rm -f "$tmp"; return 1
  fi
  progress_clear
  if [ -x "$YB_BIN" ] && cmp -s "$tmp" "$YB_BIN"; then
    say "脚本已经是最新版（$SCRIPT_VER）"; rm -f "$tmp"; return 0
  fi
  local new_ver
  new_ver=$(sed -n 's/^SCRIPT_VER="\(.*\)"/\1/p' "$tmp" | head -n 1)
  [ -f "$YB_BIN" ] && cp -a "$YB_BIN" "$YB_BIN.bak"
  mkdir -p "$(dirname "$YB_BIN")"
  install -m 0755 "$tmp" "$YB_BIN" || { err "替换 $YB_BIN 失败"; rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  # 当前进程跑的还是旧代码，回菜单只会再打开旧版菜单；更新成功直接退出，
  # 让用户重新敲 yb 进新版。更新失败走上面的 return 回菜单。
  ok "== 脚本已更新到 ${new_ver:-最新版}，请重新运行 yb"
  exit 0
}

# ---- 菜单 ----
os_name() {
local n=""
[ -r /etc/os-release ] && n=$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | head -n 1 | tr -d '"')
printf '%s' "${n:-Linux}"
}

svc_state() {
if ! has_node; then printf '%s●%s 未创建' "$C_ERR" "$C_RST"; return 0; fi
if svc_is_active; then printf '%s●%s 运行中' "$C_OK" "$C_RST"; else printf '%s○%s 已停止' "$C_ERR" "$C_RST"; fi
}

# 状态头按移动端窄屏排：每项一行，只到服务状态为止；
# 节点/端口/跳跃/伪装/SNI/开关等详情在菜单 [9] 查看当前配置里完整显示
menu_header() {
load_state
[ -t 1 ] && clear 2>/dev/null || true
printf '%s' "$C_TEAL_B"
cat <<'LOGO'
 __   __ ____
 \ \ / /| __ )
  \ V / |  _ \
   | |  | |_) |
   |_|  |____/  yamabiko
LOGO
printf '%s' "$C_RST"
printf '%s╔══════════════════════════════╗%s\n' "$C_TEAL" "$C_RST"
printf '%s║%s yamabiko 节点管理脚本 v%s %s║%s\n' "$C_TEAL" "$C_RST" "$SCRIPT_VER" "$C_TEAL" "$C_RST"
printf '%s╚══════════════════════════════╝%s\n' "$C_TEAL" "$C_RST"
printf ' 系统: %s\n' "$(os_name)"
printf ' 脚本: %s\n' "$SCRIPT_VER"
printf ' 核心: %s\n' "${CORE_VER:-未安装}"
printf ' 服务: %s\n' "$(svc_state)"
if ! has_node; then
say " 选 [1] 创建节点"
fi
echo
}

require_installed() {
is_installed && return 0
warn "还没创建节点，先选 [1] 创建节点"
return 1
}

# ask 提示语 当前值 -> 把答案写进全局 REPLY_VAL（回车保留当前值）
ask() {
local prompt="$1" cur="$2" ans
if [ -n "$cur" ];  then printf '%s [%s]: ' "$prompt" "$cur"; else printf '%s: ' "$prompt"; fi
read -r ans || ans=""
REPLY_VAL="${ans:-$cur}"
}

# 创建/重装节点：只问节点名（回车随机/保留原名），其余全默认
# （随机高位端口/跳跃、quic 伪装、按出口地自动选 SNI、随机密钥、默认网卡；
#  重装时沿用现有配置）。创建后在菜单 [3] 改配置、[4] 开关自行调整。
# 成功后直接打印分享链接方便复制
menu_install_wizard() {
load_state
local nm=""
if has_node; then
say "重装节点（沿用现有配置）"
printf '节点名 [%s]（回车保留）: ' "$NAME"
read -r nm || nm=""
[ -n "$nm" ] && NAME="$nm"
else
say "创建节点（其余全默认，创建后可在 [3]/[4] 调整）"
printf '节点名（回车随机生成）: '
read -r nm || nm=""
if [ -n "$nm" ]; then NAME="$nm"; else NAME=$(random_node_name); fi
fi
# 其余参数清空交给 do_install：新节点走默认，重装沿用 env 现有值
PORT=""; HOP=""; SNI=""; LOOK=""; PASSWORD=""; WAN_IF=""
do_install
echo
ok "节点已创建，分享链接:"
print_link both
warn "提醒: yamabiko 客户端须与核心同代（当前核心 ${CORE_VER:-未知}），跨代客户端连不上"
}

# 改一项配置：$1=说明，改完带回滚应用（不重下二进制）
apply_change() {
if apply_with_rollback; then
ok "== $1 已生效（服务已重启验证）"
return 0
else
err "== $1 没生效，已还原旧配置"
return 1
fi
}

menu_modify() {
require_installed || return 0
while true; do
menu_header
group "修改节点配置"
say "改完自动重启验证，失败自动还原"
item 1 "节点名"
item 2 "UDP 端口"
item 3 "端口跳跃"
item 4 "伪装 quic/obfs"
item 5 "重置密钥"
item 6 "WAN 网卡"
sep_line
item 0 "返回上一级"
printf '请选择: '
local c; read -r c || return 0
load_state; fill_defaults
case "$c" in
1) ask "新节点名" "$NAME"; NAME="$REPLY_VAL"; apply_change "节点名";;
2) ask "新 UDP 端口" "$PORT"; PORT="$REPLY_VAL"; apply_change "端口";;
3) ask "新跳跃范围（off 关闭）" "$HOP"; HOP="$REPLY_VAL"; apply_change "端口跳跃";;
4) if [ "$LOOK" = "quic" ];  then LOOK="obfs"; else LOOK="quic"; fi
say "伪装切换为: $LOOK"; apply_change "伪装";;
5) warn "重置密钥后旧分享链接立即失效，客户端要换新链接"
printf '回车随机生成，或输入新密钥: '
local pw; read -r pw || pw=""
if [ -n "$pw" ];  then PASSWORD="$pw"; else PASSWORD=$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n'); fi
apply_change "密钥" && print_link both;;
6) ask "WAN 网卡" "$WAN_IF"; WAN_IF="$REPLY_VAL"; apply_change "WAN 网卡";;
0) return 0;;
*) warn "没这个选项: $c";;
esac
pause_key
done
}

menu_toggles() {
require_installed || return 0
while true; do
menu_header
group "功能开关"
printf ' %s[1]%s FEC 前向纠错 当前: %s\n' "$C_TEAL" "$C_RST" "$FEC"
printf ' %s[2]%s streams 流式 当前: %s\n' "$C_TEAL" "$C_RST" "$STREAMS"
printf ' %s[3]%s multi 多客户端 当前: %s\n' "$C_TEAL" "$C_RST" "$MULTI"
sep_line
item 0 "返回上一级"
printf '请选择（切换开/关）: '
local c; read -r c || return 0
load_state; fill_defaults
case "$c" in
1) [ "$FEC" = "on" ] && FEC="off" || FEC="on"
if apply_change "FEC=$FEC"; then
warn "注意: fec 必须两端一致，分享链接不带 fec"
warn "客户端 fec 需同步开关，请重新导入链接或改客户端配置"
fi;;
2) [ "$STREAMS" = "on" ] && STREAMS="off" || STREAMS="on"; apply_change "streams=$STREAMS";;
3) [ "$MULTI" = "on" ] && MULTI="off" || MULTI="on"; apply_change "multi=$MULTI";;
0) return 0;;
*) warn "没这个选项: $c";;
esac
pause_key
done
}

menu_show_config() {
require_installed || return 0
load_state; fill_defaults
say "$ENV_FILE"
printf ' 节点名: %s\n' "$NAME"
printf ' UDP 端口: %s\n' "$PORT"
printf ' 端口跳跃: %s\n' "$HOP"
printf ' 伪装: %s\n' "$LOOK"
printf ' SNI: %s\n' "$SNI"
printf ' WAN 网卡: %s\n' "$WAN_IF"
if [ -n "$V4_EGRESS_IF" ]; then
printf ' v4 出口: %s（策略路由/WARP，默认路由已镜像进 main 表；无公网 v4，链接只出 IPv6）\n' "$V4_EGRESS_IF"
fi
local tun_addr
tun_addr=$(env_get TSUBASA_FLAGS | sed -n 's/.*-tun-addr \([^ ]*\).*/\1/p')
printf ' tun 地址: %s\n' "${tun_addr:-$TUN_ADDR}"
printf ' FEC: %s\n' "$FEC"
printf ' streams: %s\n' "$STREAMS"
printf ' multi 多客户端: %s\n' "$MULTI"
printf ' 核心版本: %s\n' "${CORE_VER:-未知}"
local masked="${PASSWORD:0:4}****"
printf ' 密钥: %s\n' "$masked"
say " （明文看 [2] 分享链接）"
say " 启动参数:"
printf ' %s\n' "$(build_flags)"
}

menu_link() {
require_installed || return 0
say ""
print_link both
}

menu_service() { # $1=restart|toggle|status|logs
require_installed || return 0
case "$1" in
restart)
svc_action restart && wait_service \
&& ok "== 服务已重启，tsub0 正常" || err "重启后服务异常，看 [8] 日志";;
toggle)
if svc_is_active; then
svc_action stop && ok "== 服务已停止"
else
svc_action start && wait_service \
&& ok "== 服务已启动" || err "启动后服务异常，看 [8] 日志"
fi;;
status) do_status;;
logs) say "实时日志（Ctrl+C 返回菜单）:"; show_logs_follow;;
esac
}

main_menu() {
as_root
install_shortcut
while true; do
menu_header
group "节点管理"
item 1 "创建 / 重装节点"
item 2 "查看分享链接"
item 3 "修改节点配置"
item 4 "功能开关"
echo
group "服务控制"
item 5 "重启服务"
item 6 "停止 / 启动服务"
item 7 "查看运行状态"
item 8 "查看实时日志"
echo
group "配置与更新"
item 9 "查看当前配置"
item 10 "更新核心（官方最新版）"
item 11 "更新脚本"
echo
group "核心管理"
item_red 12 "卸载节点"
sep_line
item 0 "退出"
printf '请选择: '
local c
if ! read -r c; then echo; return 0; fi
case "$c" in
1) menu_install_wizard;;
2) menu_link;;
3) menu_modify; continue;;
4) menu_toggles; continue;;
5) menu_service restart;;
6) menu_service toggle;;
7) menu_service status;;
8) menu_service logs; continue;;
9) menu_show_config;;
10) do_update_core;;
11) do_update_script;;
12) do_uninstall confirm;;
0) say "再见"; return 0;;
*) warn "没这个选项: $c";;
esac
pause_key
done
}

# ---- 入口 ----
usage() {
  sed -n '2,37p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'
}

main() {
  if [ $# -eq 0 ]; then
    if [ "${YB_FORCE_MENU:-}" = "1" ]; then
      main_menu            # 仅供本地干跑测试
    elif [ -t 0 ] && [ -t 1 ]; then
      main_menu            # 终端无参数（敲 yb）：直接进菜单
    else
      bootstrap_install    # curl | bash 无参数：装脚本 + yb，装完自动进菜单
    fi
    return 0
  fi
  ACTION="install"
  while [ $# -gt 0 ]; do
    case "$1" in
      --name) NAME="${2:?--name 需要参数}"; shift 2 ;;
      --port) PORT="${2:?--port 需要参数}"; shift 2 ;;
      --hop) HOP="${2:?--hop 需要参数}"; shift 2 ;;
      --sni) SNI="${2:?--sni 需要参数}"; shift 2 ;;
      --look) LOOK="${2:?--look 需要参数}"; shift 2 ;;
      --password) PASSWORD="${2:?--password 需要参数}"; shift 2 ;;
      --wan-if) WAN_IF="${2:?--wan-if 需要参数}"; shift 2 ;;
      --status) ACTION="status"; shift ;;
      --link) ACTION="link"; shift ;;
      --uninstall) ACTION="uninstall"; shift ;;
      -h|--help) usage; return 0 ;;
      *) die "未知参数: $1（--help 看用法）" ;;
    esac
  done
  case "$ACTION" in
    install) do_install; open_menu ;;
    status) do_status ;;
    link) as_root; print_link both ;;
    uninstall) do_uninstall ;;
  esac
}

main "$@"
