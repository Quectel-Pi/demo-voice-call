#!/usr/bin/env bash
# 统一安装入口：系统依赖部署，或无 sudo 的本地 sysroot 部署。
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER=""
SIP_USER=""
SIP_SECRET="${SIP_PASSWORD:-}"
DISPLAY_NAME="开发板话机"
SIP_PORT="5060"
AUTOSTART=0
SKIP_APT=0
KEEP_CONFIG=0
NO_SUDO=0
PREFIX="${PREFIX:-}"

usage() {
  cat <<'EOF'
用法：
  ./scripts/install.sh [选项]

选项：
  --server ADDR       可选预配置 SIP 服务器，例如 192.168.1.10:5060
  --user USER         可选预配置 SIP 账号
  --password PASS     可选预配置 SIP 密码（也可用 SIP_PASSWORD 环境变量）
  --name NAME         界面显示名（默认“开发板话机”）
  --sip-port PORT     本机 SIP UDP 端口（默认 5060）
  --autostart         登录图形桌面后自动启动应用
  --skip-apt          跳过 apt 更新和依赖安装/下载
  --keep-config       保留现有配置
  --no-sudo           不调用 sudo；需要时使用本地 sysroot
  --prefix DIR        安装前缀（普通模式默认 ~/.local，--no-sudo 默认 ~/voip-local）
  -h, --help          显示帮助

环境要求：Debian/Ubuntu，amd64/arm64/armhf，有图形桌面。
普通模式默认安装系统依赖；--no-sudo 模式需要已有编译工具和 GTK Python 绑定。
EOF
}

die() { printf '错误：%s\n' "$*" >&2; exit 1; }
step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

while (($#)); do
  case "$1" in
    --server) [[ $# -ge 2 ]] || die "--server 缺少参数"; SERVER="$2"; shift 2 ;;
    --user) [[ $# -ge 2 ]] || die "--user 缺少参数"; SIP_USER="$2"; shift 2 ;;
    --password) [[ $# -ge 2 ]] || die "--password 缺少参数"; SIP_SECRET="$2"; shift 2 ;;
    --name) [[ $# -ge 2 ]] || die "--name 缺少参数"; DISPLAY_NAME="$2"; shift 2 ;;
    --sip-port) [[ $# -ge 2 ]] || die "--sip-port 缺少参数"; SIP_PORT="$2"; shift 2 ;;
    --autostart) AUTOSTART=1; shift ;;
    --skip-apt) SKIP_APT=1; shift ;;
    --keep-config) KEEP_CONFIG=1; shift ;;
    --no-sudo) NO_SUDO=1; shift ;;
    --prefix) [[ $# -ge 2 ]] || die "--prefix 缺少参数"; PREFIX="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1（使用 --help 查看帮助）" ;;
  esac
done

[[ ${EUID:-$(id -u)} -ne 0 ]] || die "请以普通用户运行；普通模式会在需要时调用 sudo"
if ((NO_SUDO)); then
  PREFIX="${PREFIX:-$HOME/voip-local}"
  CONF="${CONF:-$PREFIX/etc/voipd.conf}"
else
  PREFIX="${PREFIX:-$HOME/.local}"
  CONF="${CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/voipd/voipd.conf}"
fi
BIN="$PREFIX/bin"
APPDIR="$PREFIX/share/voip"
SYSROOT="$PREFIX/sysroot"
DEBDIR="$PREFIX/debs"

if [[ -n "$SIP_USER" ]]; then
  [[ "$SIP_USER" =~ ^[A-Za-z0-9_.-]+$ ]] || die "账号只能包含字母、数字、点、下划线和连字符"
fi
[[ "$DISPLAY_NAME" != *$'\n'* && "$DISPLAY_NAME" != *$'\r'* ]] || die "显示名不能包含换行"
[[ "$SIP_SECRET" != *$'\n'* && "$SIP_SECRET" != *$'\r'* ]] || die "密码不能包含换行"

SERVER_HOST=""
SERVER_PORT="5060"
if [[ -n "$SERVER" ]]; then
  SERVER="${SERVER#sip:}"
  SERVER="${SERVER%/}"
  [[ "$SERVER" != *$'\n'* && "$SERVER" != *$'\r'* && "$SERVER" != *' '* ]] || die "服务器地址格式无效"
  SERVER_HOST="$SERVER"
  if [[ "$SERVER" =~ ^([^:]+):([0-9]+)$ ]]; then
    SERVER_HOST="${BASH_REMATCH[1]}"
    SERVER_PORT="${BASH_REMATCH[2]}"
  fi
  [[ "$SERVER_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
    || die "服务器仅支持 IPv4 或普通域名；当前值无效：$SERVER_HOST"
fi
[[ "$SERVER_PORT" =~ ^[0-9]+$ ]] && ((SERVER_PORT >= 1 && SERVER_PORT <= 65535)) \
  || die "服务器端口无效：$SERVER_PORT"
if [[ -n "$SERVER" || -n "$SIP_USER" || -n "$SIP_SECRET" ]]; then
  [[ -n "$SERVER" && -n "$SIP_USER" ]] \
    || die "预配置时 --server 和 --user 必须同时提供；也可以不传参数，启动后在界面填写"
fi
[[ "$SIP_PORT" =~ ^[0-9]+$ ]] && ((SIP_PORT >= 1 && SIP_PORT <= 65535)) \
  || die "本机 SIP 端口无效：$SIP_PORT"

[[ -r /etc/os-release ]] || die "无法识别系统（缺少 /etc/os-release）"
# shellcheck disable=SC1091
source /etc/os-release
case "${ID:-}" in debian|ubuntu) ;; *) die "目前只支持 Debian/Ubuntu，检测到 ${ID:-unknown}" ;; esac
command -v dpkg >/dev/null || die "缺少 dpkg"
ARCH="$(dpkg --print-architecture)"
case "$ARCH" in amd64|arm64|armhf) ;; *) die "暂未验证的 CPU 架构：$ARCH" ;; esac

step "目标环境：${PRETTY_NAME:-$ID} / $ARCH"
printf '安装用户：%s\n安装前缀：%s\n本机端口：%s/udp\n' "$USER" "$PREFIX" "$SIP_PORT"
if [[ -n "$SERVER_HOST" ]]; then
  printf '预配置服务器：%s:%s\n预配置账号：%s\n' "$SERVER_HOST" "$SERVER_PORT" "$SIP_USER"
else
  echo "SIP 账号：未预配置，首次启动后在登录页填写"
fi

if ((NO_SUDO == 0 && SKIP_APT == 0)); then
  step "联网安装编译、界面与音频依赖"
  command -v sudo >/dev/null || die "缺少 sudo；无管理员权限时请使用 --no-sudo"
  sudo apt-get update
  CHAT_PKGS=()
  if apt-cache show linphone-common >/dev/null 2>&1; then CHAT_PKGS=(linphone-common); fi
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y \
    build-essential pkg-config liblinphone-dev "${CHAT_PKGS[@]}" libmediastreamer-dev libglib2.0-dev \
    python3 python3-gi gir1.2-gtk-4.0 gir1.2-adw-1 gir1.2-gstreamer-1.0 \
    gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
    pipewire pipewire-pulse wireplumber pulseaudio-utils dbus-user-session
fi

step "检查编译和界面依赖"
for cmd in g++ make python3; do command -v "$cmd" >/dev/null || die "缺少 $cmd"; done
python3 -c "import gi; gi.require_version('Gtk','4.0'); gi.require_version('Adw','1')" 2>/dev/null \
  || die "缺少 python3-gi / gir1.2-gtk-4.0 / gir1.2-adw-1"

HAVE_SYSDEV=0
if [[ -f /usr/include/linphone/core.h ]] && \
   { [[ -f /usr/include/linphone/api/c-account-params.h ]] || \
     [[ -f /usr/share/belr/grammars/identity_grammar ]]; }; then
  HAVE_SYSDEV=1
fi
DATA_RESOURCES_DIR=""
MULTIARCH="$(g++ -print-multiarch)"
[[ -n "$MULTIARCH" ]] || die "无法确定 multiarch 库目录"

if ((HAVE_SYSDEV == 0 && NO_SUDO == 0)); then
  die "liblinphone 开发包或聊天语法资源不完整；请安装依赖，或使用 --no-sudo"
fi

if ((HAVE_SYSDEV == 0 && NO_SUDO == 1)); then
  step "准备本地 sysroot（$SYSROOT）"
  if ((SKIP_APT == 0)); then
    install -d "$DEBDIR" "$SYSROOT"
    DEV_PKGS="liblinphone-dev liblinphone10 liblinphone++10 libbelcard-dev libbellesip-dev
              libbelr-dev libmediastreamer-dev libortp-dev libbctoolbox-dev
              libglib2.0-dev libmount-dev libffi-dev libpcre2-dev zlib1g-dev"
    RUN_PKGS="linphone-common libbctoolbox1 libbelcard1 libbellesip1 libbelr1 libmediastreamer11 libortp15
              libsoci-core4.0 libsoci-sqlite3-4.0
              libbzrtp0 libsrtp2-1 libglew2.2 libturbojpeg libantlr3c-3.4-0"
    # shellcheck disable=SC2086
    (cd "$DEBDIR" && apt-get download $DEV_PKGS $RUN_PKGS)
    for deb in "$DEBDIR"/*.deb; do dpkg-deb -x "$deb" "$SYSROOT"; done
  fi
  LIBDIR="$SYSROOT/usr/lib/$MULTIARCH"
  [[ -f "$SYSROOT/usr/include/linphone/core.h" ]] \
    || die "本地 sysroot 不完整；请去掉 --skip-apt 下载依赖"
  [[ -d "$LIBDIR" ]] || die "找不到本地库目录：$LIBDIR"
  rm -f "$LIBDIR/libgio-2.0.a" "$LIBDIR/libglib-2.0.a" "$LIBDIR/libgobject-2.0.a" \
        "$LIBDIR/libgio-2.0.so" "$LIBDIR/libglib-2.0.so" "$LIBDIR/libgobject-2.0.so"
  DATA_RESOURCES_DIR="$SYSROOT/usr/share"
fi

step "编译并安装到 $PREFIX"
if ((HAVE_SYSDEV)); then
  make -B -C "$PROJECT_DIR/src/voipd"
  VOIPD_BUILD="$PROJECT_DIR/build/voipd"
else
  VOIPD_BUILD="$PREFIX/build/voipd"
  install -d "$(dirname "$VOIPD_BUILD")"
  g++ -O2 -Wno-deprecated-declarations -std=c++17 \
    -I"$SYSROOT/usr/include" \
    -I"$SYSROOT/usr/include/glib-2.0" \
    -I"$LIBDIR/glib-2.0/include" \
    -DVOIP_WITH_BELR \
    -o "$VOIPD_BUILD" "$PROJECT_DIR/src/voipd/voipd.cpp" \
    -L"$LIBDIR" -Wl,--disable-new-dtags -Wl,-rpath,"$LIBDIR" \
    -llinphone -lmediastreamer -lortp -lbelcard -lbctoolbox -lbellesip -lbelr \
    -l:libsoci_core.so.4.0 -l:libsoci_sqlite3.so.4.0 \
    -l:libgio-2.0.so.0 -l:libgobject-2.0.so.0 -l:libglib-2.0.so.0
fi
install -d "$BIN" "$APPDIR/ui" "$APPDIR/assets"
install -m 0755 "$VOIPD_BUILD" "$BIN/voipd"
install -m 0644 "$PROJECT_DIR/src/ui/voipapp.py" "$APPDIR/ui/voipapp.py"
install -m 0644 "$PROJECT_DIR/src/ui/style.css" "$APPDIR/ui/style.css"
install -m 0644 "$PROJECT_DIR/assets/ring.wav" "$APPDIR/assets/ring.wav"
install -m 0755 "$PROJECT_DIR/scripts/run-app.sh" "$BIN/run-app.sh"

HAD_CONFIG=0
[[ -f "$CONF" ]] && HAD_CONFIG=1
# 旧服务会与统一运行脚本竞争；只停用，不删除用户文件。
systemctl --user disable --now voip-ui.service voipd.service 2>/dev/null || true
if ((KEEP_CONFIG == 0)) || [[ ! -f "$CONF" ]]; then
  if ((HAD_CONFIG)); then
    BACKUP="$CONF.bak.$(date +%Y%m%d-%H%M%S)"
    cp -a "$CONF" "$BACKUP"
    chmod 0600 "$BACKUP"
    printf '原配置已备份：%s\n' "$BACKUP"
  fi
  install -d -m 0700 "$(dirname "$CONF")"
  chmod 0700 "$(dirname "$CONF")"
  umask 077
  CONFIG_SERVER=""
  [[ -z "$SERVER_HOST" ]] || CONFIG_SERVER="sip:$SERVER_HOST:$SERVER_PORT"
  cat >"$CONF" <<EOF
# 由 scripts/install.sh 生成。密码文件权限为 0600。
[account]
user=$SIP_USER
secret=$SIP_SECRET
server=$CONFIG_SERVER
sip_port=$SIP_PORT
display_name=$DISPLAY_NAME
capture_device=
playback_device=
data_resources_dir=$DATA_RESOURCES_DIR

[general]
auto_answer=false
no_answer_timeout=60
verbose=false
EOF
  chmod 0600 "$CONF"
else
  chmod 0600 "$CONF"
  printf '保留已有配置：%s\n' "$CONF"
fi

if ((AUTOSTART)); then
  step "配置图形桌面登录后自动启动"
  [[ "$BIN" != *' '* ]] || die "安装路径含空格，无法安全生成 desktop Exec"
  install -d "$HOME/.config/autostart"
  cat >"$HOME/.config/autostart/voip-demo.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=VoIP Demo
Comment=开发板 SIP 语音通话应用
Exec=$BIN/run-app.sh
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
fi

step "部署后静态自检"
"$PROJECT_DIR/scripts/board-check.sh" --binary "$BIN/voipd" --config "$CONF"

cat <<EOF

部署完成。
在开发板图形桌面的终端运行：
  $BIN/run-app.sh

关闭窗口会同时停止本次启动的 voipd。日志目录：
  \${XDG_RUNTIME_DIR:-/tmp}/voip-demo/
EOF
