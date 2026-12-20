#!/usr/bin/env bash
# yamabiko-node-install.sh — tsubasa (Yamabiko) 节点一键安装 + 菜单管理
#
# 用法:
#   curl -fsSL <本脚本 raw 地址> | sudo bash   # 只装脚本 + yb 快捷命令，装完自动进菜单，
#                                              # 在菜单 [1] 手动创建节点（不自动建节点）
#   sudo yb                                    # 管理菜单（移动端单列排版）
#   bash yamabiko-node-install.sh [选项]        # 带参数 -> 一键创建节点（兼容旧用法）
#   bash yamabiko-node-install.sh --status | --link | --uninstall
#
# 选项:
#   --name NAME       节点名（分享链接 # 后面），默认沿用已装的或 hostname；
#                     菜单向导里可自定义或回车随机生成
#   --port N          UDP 监听端口，默认随机高位端口（40000-59999）
#   --hop A-B         端口跳跃范围，默认与端口同千位段的高位范围；--hop off 关闭
#   --sni NAME        握手伪装域名（look quic 的 look-site），默认 www.cloudflare.com
#   --look quic|obfs  握手伪装，默认 quic；obfs（旧值 off 同义）走 -obfs
#   --password PW     连接密钥，默认随机（重跑保留原有密钥）
#   --wan-if IF       WAN 网卡，默认取默认路由的网卡
#   -h, --help        本帮助
#
# 核心二进制来自上游官方 AFK-in-RL/tsubasa 的 GitHub Release 最新版，
# 下载对应架构的 tar.gz 并用官方 SHA256SUMS 校验。
# 菜单交互参考 singbox-lite（状态头 + 分组编号菜单），代码为本项目重写。
set -uo pipefail

SCRIPT_VER="2.1.0"
UPSTREAM_REPO="AFK-in-RL/tsubasa"
SELF_RAW_URL="https://raw.githubusercontent.com/troublessh/yb-node-install/main/yamabiko-node-install.sh"

# 路径（YB_TEST_ROOT 仅供本地干跑测试时把落点挪进沙盒，正常使用不要设）
ROOT_PREFIX="${YB_TEST_ROOT:-}"
ENV_DIR="$ROOT_PREFIX/etc/tsubasa"
ENV_FILE="$ENV_DIR/tun.env"
UNIT="$ROOT_PREFIX/etc/systemd/system/tsubasa-tun.service"
BIN="$ROOT_PREFIX/usr/local/bin/tsubasa-tun"
NETSH="$ROOT_PREFIX/usr/local/bin/tsubasa-net.sh"
YB_BIN="$ROOT_PREFIX/usr/local/bin/yb"
SVC="tsubasa-tun.service"
TUN_ADDR="10.9.0.1/24"

# ---- 全局状态（env 文件是唯一状态源，load_state 把它读进这些变量） ----
NAME=""; PORT=""; HOP=""; SNI=""; LOOK=""; PASSWORD=""; WAN_IF=""
FEC="on"; STREAMS="on"; MULTI="on"; CORE_VER=""
ACTION=""

# ---- 输出小工具 ----
if [ -t 1 ]; then
  C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_DIM=$'\033[2m'; C_RST=$'\033[0m'
else
  C_OK=""; C_WARN=""; C_ERR=""; C_DIM=""; C_RST=""
fi
# QUIET=1 时 say/ok/warn 全部静默（安装过程不刷屏），只有 err 还出声
QUIET=0
say()  { [ "$QUIET" = "1" ] || printf '%s\n' "$*"; }
ok()   { [ "$QUIET" = "1" ] || printf '%s%s%s\n' "$C_OK" "$*" "$C_RST"; }
warn() { [ "$QUIET" = "1" ] || printf '%s%s%s\n' "$C_WARN" "$*" "$C_RST"; }
err()  { printf '%s%s%s\n' "$C_ERR" "$*" "$C_RST" >&2; }
die()  { err "错误: $*"; exit 1; }

as_root() {
  [ -n "$ROOT_PREFIX" ] && return 0
  [ "$(id -u)" -eq 0 ] || die "需要 root 运行（sudo bash $0，或装好后 sudo yb）"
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
    WAN_IF=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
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

validate_state() {
  valid_name "$NAME"       || { err "节点名不对（不能为空、不能有空白或 #）: $NAME"; return 1; }
  valid_port "$PORT"       || { err "端口不对（1-65535）: $PORT"; return 1; }
  valid_hop "$HOP"         || { err "端口跳跃格式应为 45000-45999 或 off: $HOP"; return 1; }
  valid_sni "$SNI"         || { err "SNI 域名不对: $SNI"; return 1; }
  case "$LOOK" in quic|obfs) ;; *) err "伪装只能是 quic 或 obfs: $LOOK"; return 1 ;; esac
  valid_password "$PASSWORD" || { err "密钥不能为空、不能有空白或 @/?#"; return 1; }
  [ -n "$WAN_IF" ]         || { err "找不到默认路由网卡，用 --wan-if 指定"; return 1; }
  return 0
}

# ---- 分享链接 ----
public_ip() { # $1 = 4|6
  local ip=""
  ip=$(curl -"$1" -fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)
  if [ -z "$ip" ] && [ "$1" = "4" ]; then
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)
  fi
  printf '%s' "$ip"
}

make_link() { # $1 = IP（v6 自动加方括号）
  local ip="$1" q host
  if [ "$LOOK" = "quic" ] && [ -n "$SNI" ]; then q="look=quic&sni=$SNI"; else q="obfs=quic"; fi
  if [ -n "$HOP" ] && [ "$HOP" != "off" ]; then q="$q&hop=$HOP"; fi
  case "$ip" in *:*) host="[$ip]" ;; *) host="$ip" ;; esac
  printf 'tsubasa://%s@%s:%s?%s#%s\n' "$PASSWORD" "$host" "$PORT" "$q" "$NAME"
}

print_link() { # $1 = 4|6|both，默认 4
  load_state; fill_defaults
  [ -n "$(env_get TSUBASA_PASSWORD)" ] || die "还没有节点，先敲 yb 在菜单 [1] 创建"
  local fam="${1:-4}" ip
  if [ "$fam" = "4" ] || [ "$fam" = "both" ]; then
    ip=$(public_ip 4); [ -n "$ip" ] || ip="<公网IPv4>"
    make_link "$ip"
  fi
  if [ "$fam" = "6" ] || [ "$fam" = "both" ]; then
    ip=$(public_ip 6)
    if [ -n "$ip" ]; then make_link "$ip"; else warn "（没探到公网 IPv6，跳过 v6 链接）"; fi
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

latest_tag() { # 查官方最新 release 的 tag，如 v300.04
  curl -fsSL --retry 3 --connect-timeout 15 \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$UPSTREAM_REPO/releases/latest" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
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
  say "== 下载官方核心 $tag（$archive）"
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp/$archive" "$base/$archive"; then
    err "下载失败: $base/$archive"; rm -rf "$tmp"; return 1
  fi
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp/$sums" "$base/$sums"; then
    err "下载官方校验文件失败: $base/$sums"; rm -rf "$tmp"; return 1
  fi
  if ! (cd "$tmp" && sha256sum -c --ignore-missing "$sums" >/dev/null 2>&1); then
    err "sha256 校验失败（与官方 $sums 不一致），已中止"; rm -rf "$tmp"; return 1
  fi
  ok "== sha256 校验通过（官方 $sums）"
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
  say "== 核心已装: $("$BIN" -version 2>/dev/null | head -n 1 || echo "$tag")"
  return 0
}

# ---- 写配置并（重）启服务：安装与菜单修改共用 ----
build_flags() {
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
YAMABIKO_NODE_NAME=$NAME
YAMABIKO_FEC=$FEC
YAMABIKO_STREAMS=$STREAMS
YAMABIKO_MULTI=$MULTI
YAMABIKO_CORE_VERSION=$CORE_VER
EOF
  )
  chmod 600 "$ENV_FILE"
}

write_netsh() {
  local hopt=""
  [ "$HOP" = "off" ] || hopt="${HOP/-/:}"
  mkdir -p "$(dirname "$NETSH")"
  cat > "$NETSH" <<EOF
#!/bin/sh
# tsubasa-net: 端口跳跃重定向 + tsub0 FORWARD 放行（幂等；由 yamabiko-node-install.sh 生成）
PORT=$PORT
HOP="$hopt"
WAN_IF="$WAN_IF"
if [ -n "\$HOP" ]; then
  iptables -t nat -C PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT" 2>/dev/null \\
    || iptables -t nat -A PREROUTING -i "\$WAN_IF" -p udp -m multiport --dports "\$HOP" -j REDIRECT --to-ports "\$PORT"
fi
iptables -C FORWARD -i tsub0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i tsub0 -j ACCEPT
iptables -C FORWARD -o tsub0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -o tsub0 -j ACCEPT
EOF
  chmod 755 "$NETSH"
}

write_unit() {
  mkdir -p "$(dirname "$UNIT")"
  cat > "$UNIT" <<EOF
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
    if systemctl is-active --quiet "$SVC" 2>/dev/null && ip link show tsub0 >/dev/null 2>&1; then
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
  systemctl daemon-reload || return 1
  systemctl enable "$SVC" >/dev/null 2>&1 || true
  systemctl restart "$SVC" || return 1
  if ! wait_service; then
    err "服务没起来，最近日志:"
    journalctl -u "$SVC" -n 20 --no-pager >&2 2>/dev/null || true
    return 1
  fi
  ufw_allow
  return 0
}

# 带回滚地应用修改：先备份 env/netsh/unit，失败自动还原旧配置并重启
apply_with_rollback() {
  local bak
  bak=$(mktemp -d) || return 1
  [ -f "$ENV_FILE" ] && cp -a "$ENV_FILE" "$bak/tun.env"
  [ -f "$NETSH" ] && cp -a "$NETSH" "$bak/tsubasa-net.sh"
  [ -f "$UNIT" ] && cp -a "$UNIT" "$bak/tsubasa-tun.service"
  if apply_config; then
    rm -rf "$bak"; return 0
  fi
  warn "新配置没跑起来，正在还原旧配置..."
  [ -f "$bak/tun.env" ] && cp -a "$bak/tun.env" "$ENV_FILE"
  [ -f "$bak/tsubasa-net.sh" ] && cp -a "$bak/tsubasa-net.sh" "$NETSH"
  [ -f "$bak/tsubasa-tun.service" ] && cp -a "$bak/tsubasa-tun.service" "$UNIT"
  rm -rf "$bak"
  load_state
  systemctl daemon-reload 2>/dev/null || true
  systemctl restart "$SVC" 2>/dev/null || true
  if wait_service; then warn "已还原旧配置，服务恢复运行"; else err "旧配置也没恢复，请看日志: journalctl -u $SVC"; fi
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
  as_root
  command -v systemctl >/dev/null 2>&1 || die "没有 systemd（容器环境请用 docker 配方）"
  [ -d "$ROOT_PREFIX/etc/apt" ] || [ -d /etc/apt ] || die "这个脚本只面向 Debian/Ubuntu"
  detect_arch >/dev/null || die "不支持的架构: $(uname -m)"
  ensure_deps || die "依赖安装失败"
  install_shortcut
  [ -x "$YB_BIN" ] || die "快捷命令 yb 安装失败"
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
  local need=()
  command -v curl >/dev/null 2>&1 || need+=(curl ca-certificates)
  command -v iptables >/dev/null 2>&1 || need+=(iptables)
  command -v ip >/dev/null 2>&1 || need+=(iproute2)
  command -v tar >/dev/null 2>&1 || need+=(tar)
  if [ "${#need[@]}" -gt 0 ]; then
    say "== 安装依赖: ${need[*]}"
    if [ "$QUIET" = "1" ]; then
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
# 全程静默（QUIET），成功不打印任何信息，失败才 err 出声
do_install() {
  QUIET=1
  as_root
  command -v systemctl >/dev/null 2>&1 || die "没有 systemd（容器环境请用 docker 配方）"
  [ -d "$ROOT_PREFIX/etc/apt" ] || [ -d /etc/apt ] || die "这个脚本只面向 Debian/Ubuntu"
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
  fill_defaults
  validate_state || die "参数校验没过，见上"

  local tag
  tag=$(latest_tag)
  [ -n "$tag" ] || die "查不到官方最新版（GitHub API 不通或被限流），稍后再试"
  download_core "$tag" || die "核心下载/校验失败，见上"

  apply_with_rollback || die "服务启动失败，见上日志"
  install_shortcut
  QUIET=0
}

do_status() {
  as_root
  systemctl is-active "$SVC" 2>/dev/null || true
  systemctl status "$SVC" --no-pager -n 5 2>/dev/null | head -n 12 || true
  ip -4 addr show tsub0 2>/dev/null | head -n 3 || say "(没有 tsub0)"
  [ -f "$ENV_FILE" ] && print_link 4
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
  systemctl disable --now "$SVC" 2>/dev/null || true
  if [ -n "$PORT" ] && [ -n "$WAN_IF" ] && [ -n "$HOP" ] && [ "$HOP" != "off" ]; then
    iptables -t nat -D PREROUTING -i "$WAN_IF" -p udp -m multiport \
      --dports "${HOP/-/:}" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
  fi
  iptables -D FORWARD -i tsub0 -j ACCEPT 2>/dev/null || true
  iptables -D FORWARD -o tsub0 -j ACCEPT 2>/dev/null || true
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    [ -n "$PORT" ] && ufw delete allow "$PORT/udp" >/dev/null 2>&1 || true
    if [ -n "$HOP" ] && [ "$HOP" != "off" ]; then
      ufw delete allow "${HOP/-/:}/udp" >/dev/null 2>&1 || true
    fi
  fi
  rm -f "$UNIT" "$NETSH" "$BIN" "$BIN.bak" "$YB_BIN"
  rm -rf "$ENV_DIR"
  systemctl daemon-reload 2>/dev/null || true
  ok "== 已卸载 tsubasa-tun（含 ufw 放行与快捷命令 yb）"
}

# ---- 更新核心 / 更新脚本 ----
do_update_core() {
  as_root
  is_installed || { warn "还没创建节点，先选 [1] 创建节点"; return 1; }
  load_state
  local tag
  tag=$(latest_tag)
  [ -n "$tag" ] || { err "查不到官方最新版（GitHub API 不通或被限流）"; return 1; }
  say "当前核心: ${CORE_VER:-未知}   官方最新: $tag"
  if [ "$tag" = "$CORE_VER" ]; then
    local ans
    printf '已经是最新版，还要重装一遍吗 [y/N]: '
    read -r ans || ans=""
    case "$ans" in y|Y) ;; *) say "已取消"; return 0 ;; esac
  fi
  download_core "$tag" || return 1
  if apply_with_rollback; then
    ok "== 核心已更新到 $CORE_VER，服务运行正常"
  else
    warn "新核心没跑起来，尝试回滚旧二进制..."
    if [ -f "$BIN.bak" ]; then
      cp -a "$BIN.bak" "$BIN"
      systemctl restart "$SVC" 2>/dev/null || true
      wait_service && warn "已回滚旧核心" || err "回滚后服务仍异常，请看日志"
    fi
    return 1
  fi
}

do_update_script() {
  as_root
  local tmp
  tmp=$(mktemp) || return 1
  say "== 从 troublessh/yb-node-install 拉最新脚本"
  if ! curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp" "$SELF_RAW_URL"; then
    err "下载失败: $SELF_RAW_URL"; rm -f "$tmp"; return 1
  fi
  if ! head -n 1 "$tmp" | grep -q '^#!' || ! bash -n "$tmp" 2>/dev/null; then
    err "下下来的脚本语法不对，已中止（未替换）"; rm -f "$tmp"; return 1
  fi
  if [ -x "$YB_BIN" ] && cmp -s "$tmp" "$YB_BIN"; then
    say "脚本已经是最新版（$SCRIPT_VER）"; rm -f "$tmp"; return 0
  fi
  [ -f "$YB_BIN" ] && cp -a "$YB_BIN" "$YB_BIN.bak"
  mkdir -p "$(dirname "$YB_BIN")"
  install -m 0755 "$tmp" "$YB_BIN" || { err "替换 $YB_BIN 失败"; rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  ok "== 脚本已更新，退出后重新敲 yb 生效"
}

# ---- 菜单 ----
os_name() {
local n=""
[ -r /etc/os-release ] && n=$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | head -n 1 | tr -d '"')
printf '%s' "${n:-Linux}"
}

svc_state() {
if ! has_node; then printf '未创建'; return 0; fi
if systemctl is-active --quiet "$SVC" 2>/dev/null; then printf '● 运行中'; else printf '○ 已停止'; fi
}

# 状态头按移动端窄屏排：每项一行，不超宽
menu_header() {
load_state
clear 2>/dev/null || true
say "╔══════════════════════════╗"
say "║ Yamabiko 节点管理 yb ║"
say "╚══════════════════════════╝"
printf ' 系统: %s\n' "$(os_name)"
printf ' 脚本: %s\n' "$SCRIPT_VER"
printf ' 核心: %s\n' "${CORE_VER:-未安装}"
printf ' 服务: %s\n' "$(svc_state)"
if has_node; then
printf ' 节点: %s\n' "${NAME:-?}"
printf ' UDP: %s\n' "${PORT:-?}"
printf ' 跳跃: %s\n' "${HOP:-off}"
printf ' 伪装: %s\n' "${LOOK:-?}"
printf ' SNI: %s\n' "${SNI:-?}"
printf ' FEC: %s\n' "$FEC"
printf ' streams: %s\n' "$STREAMS"
printf ' multi: %s\n' "$MULTI"
else
say " 节点: 未创建"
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

menu_install_wizard() {
load_state
local had_name="$NAME"
fill_defaults
if has_node; then
say "重装节点，回车用括号里的值"
else
say "创建节点，回车用括号里的值"
fi
say "核心装官方最新版"
if [ -n "$had_name" ]; then
ask "节点名" "$NAME"; NAME="$REPLY_VAL"
else
printf '节点名（回车随机生成）: '
local nm; read -r nm || nm=""
if [ -n "$nm" ]; then NAME="$nm"; else NAME=$(random_node_name); fi
fi
ask "UDP 监听端口" "$PORT"; PORT="$REPLY_VAL"
ask "端口跳跃范围（off 关闭）" "$HOP"; HOP="$REPLY_VAL"
ask "握手伪装 quic/obfs" "$LOOK"; LOOK="$REPLY_VAL"
ask "伪装域名 SNI" "$SNI"; SNI="$REPLY_VAL"
ask "WAN 网卡" "$WAN_IF"; WAN_IF="$REPLY_VAL"
local pw_hint="回车保留现有密钥"
[ -n "$(env_get TSUBASA_PASSWORD)" ] || pw_hint="回车随机生成"
printf '连接密钥（%s）: ' "$pw_hint"
local pw; read -r pw || pw=""
[ -n "$pw" ] && PASSWORD="$pw"
echo
printf ' 节点: %s\n' "$NAME"
printf ' UDP: %s\n' "$PORT"
printf ' 跳跃: %s\n' "$HOP"
printf ' 伪装: %s\n' "$LOOK"
printf ' SNI: %s\n' "$SNI"
printf ' 网卡: %s\n' "$WAN_IF"
printf '确认创建 [Y/n]: '
local ans; read -r ans || ans=""
case "$ans" in n|N|no|NO) say "已取消"; return 0;; esac
do_install
}

# 改一项配置：$1=说明，改完带回滚应用（不重下二进制）
apply_change() {
if apply_with_rollback; then
ok "== $1 已生效（服务已重启验证）"
else
err "== $1 没生效，已还原旧配置"
fi
}

menu_modify() {
require_installed || return 0
while true; do
menu_header
say "改完自动重启验证，失败自动还原"
say " [1] 节点名"
say " [2] UDP 端口"
say " [3] 端口跳跃"
say " [4] 伪装域名 SNI"
say " [5] 伪装 quic/obfs"
say " [6] 重置密钥"
say " [7] WAN 网卡"
say " ────────────────────"
say " [0] 返回上一级"
printf '请选择: '
local c; read -r c || return 0
load_state; fill_defaults
case "$c" in
1) ask "新节点名" "$NAME"; NAME="$REPLY_VAL"; apply_change "节点名";;
2) ask "新 UDP 端口" "$PORT"; PORT="$REPLY_VAL"; apply_change "端口";;
3) ask "新跳跃范围（off 关闭）" "$HOP"; HOP="$REPLY_VAL"; apply_change "端口跳跃";;
4) ask "新 SNI 域名" "$SNI"; SNI="$REPLY_VAL"; apply_change "SNI";;
5) if [ "$LOOK" = "quic" ];  then LOOK="obfs"; else LOOK="quic"; fi
say "伪装切换为: $LOOK"; apply_change "伪装";;
6) warn "重置密钥后旧分享链接立即失效，客户端要换新链接"
printf '回车随机生成，或输入新密钥: '
local pw; read -r pw || pw=""
if [ -n "$pw" ];  then PASSWORD="$pw"; else PASSWORD=$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n'); fi
apply_change "密钥" && print_link both;;
7) ask "WAN 网卡" "$WAN_IF"; WAN_IF="$REPLY_VAL"; apply_change "WAN 网卡";;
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
say "gateway 是节点模式核心"
say "不提供开关"
printf ' [1] FEC 前向纠错 当前: %s\n' "$FEC"
printf ' [2] streams 流式 当前: %s\n' "$STREAMS"
printf ' [3] multi 多路径 当前: %s\n' "$MULTI"
say " ────────────────────"
say " [0] 返回上一级"
printf '请选择（切换开/关）: '
local c; read -r c || return 0
load_state; fill_defaults
case "$c" in
1) [ "$FEC" = "on" ] && FEC="off" || FEC="on"; apply_change "FEC=$FEC";;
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
printf ' FEC: %s\n' "$FEC"
printf ' streams: %s\n' "$STREAMS"
printf ' multi: %s\n' "$MULTI"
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
systemctl restart "$SVC" && wait_service \
&& ok "== 服务已重启，tsub0 正常" || err "重启后服务异常，看 [8] 日志";;
toggle)
if systemctl is-active --quiet "$SVC" 2>/dev/null; then
systemctl stop "$SVC" && ok "== 服务已停止"
else
systemctl start "$SVC" && wait_service \
&& ok "== 服务已启动" || err "启动后服务异常，看 [8] 日志"
fi;;
status) do_status;;
logs) say "实时日志（Ctrl+C 退出）:"; journalctl -u "$SVC" -f --no-pager || true;;
esac
}

main_menu() {
as_root
install_shortcut
while true; do
menu_header
say "【节点管理】"
say " [1] 创建 / 重装节点"
say " [2] 查看分享链接"
say " [3] 修改节点配置"
say " [4] 功能开关"
echo
say "【服务控制】"
say " [5] 重启服务"
say " [6] 停止 / 启动服务"
say " [7] 查看运行状态"
say " [8] 查看实时日志"
echo
say "【配置与更新】"
say " [9] 查看当前配置"
say " [10] 更新核心（官方最新版）"
say " [11] 更新脚本"
echo
say "【核心管理】"
say " [12] 卸载节点"
say " ────────────────────"
say " [0] 退出"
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
8) menu_service logs;;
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
  sed -n '2,24p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'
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
