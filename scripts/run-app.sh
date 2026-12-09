#!/usr/bin/env bash
# 统一运行入口：voipd -> GTK UI，退出时回收本次启动的进程。
set -uo pipefail

APP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SESSION_DIR="${VOIP_SESSION_DIR:-${XDG_RUNTIME_DIR:-/tmp}/voip-demo}"
CONFIG="${VOIP_CONFIG:-}"

mkdir -p "$SESSION_DIR"

if [[ -z "$CONFIG" ]]; then
  if [[ -f "$APP_ROOT/etc/voipd.conf" ]]; then
    CONFIG="$APP_ROOT/etc/voipd.conf"
  elif [[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/voipd/voipd.conf" ]]; then
    CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/voipd/voipd.conf"
  elif [[ -f "$APP_ROOT/.runtime/voipd.conf" ]]; then
    CONFIG="$APP_ROOT/.runtime/voipd.conf"
  fi
fi

find_voipd() {
  local candidate
  for candidate in \
    "$APP_ROOT/bin/voipd" \
    "$APP_ROOT/build/voipd" \
    "$HOME/.local/bin/voipd" \
    "$HOME/voip-local/bin/voipd"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  command -v voipd 2>/dev/null || return 1
}

VOIPD_BIN="${VOIPD_BIN:-$(find_voipd)}"
if [[ -n "${VOIP_UI_SCRIPT:-}" ]]; then
  UI_SCRIPT="$VOIP_UI_SCRIPT"
elif [[ -f "$APP_ROOT/src/ui/voipapp.py" ]]; then
  UI_SCRIPT="$APP_ROOT/src/ui/voipapp.py"
else
  UI_SCRIPT="$APP_ROOT/share/voip/ui/voipapp.py"
fi
VOIP_LOG="${VOIP_LOG:-0}"
LOG_TO_TERMINAL=0
case "${VOIP_LOG,,}" in 1|true|yes|on) LOG_TO_TERMINAL=1 ;; esac
VOIPD_PID=""
UI_PID=""

stop_pid() {
  local pid="$1"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 0
  kill "$pid" 2>/dev/null || return 0
  for _ in {1..20}; do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  trap - EXIT INT TERM HUP
  stop_pid "$UI_PID"
  stop_pid "$VOIPD_PID"
  echo "[voip] UI 和 voipd 已关闭"
}

trap cleanup EXIT
trap 'exit 130' INT TERM HUP

[[ -x "$VOIPD_BIN" ]] || { echo "找不到 voipd，请先安装或设置 VOIPD_BIN" >&2; exit 1; }
[[ -f "$UI_SCRIPT" ]] || { echo "找不到 UI: $UI_SCRIPT" >&2; exit 1; }
[[ -f "$CONFIG" ]] || { echo "找不到配置: $CONFIG" >&2; exit 1; }
printf '[voip] 后台：%s\n[voip] 界面：%s\n[voip] 配置：%s\n' "$VOIPD_BIN" "$UI_SCRIPT" "$CONFIG"

# 兼容旧部署：旧的用户服务会让 voipd 常驻，与本脚本的统一生命周期冲突。
if command -v systemctl >/dev/null 2>&1 && \
   systemctl --user is-active --quiet voipd.service 2>/dev/null; then
  echo "[voip] 停止并禁用旧的 voipd/voip-ui 用户服务"
  systemctl --user disable --now voip-ui.service voipd.service 2>/dev/null || true
  sleep 1
fi

if gdbus call --session --dest org.example.Voip1 \
     --object-path /org/example/Voip1 \
     --method org.example.Voip1.GetSnapshot >/dev/null 2>&1; then
  echo "已有 voipd 正在运行，请先关闭旧实例" >&2
  exit 1
fi

echo "[voip] 启动通话守护进程"
# 隔离 liblinphone 数据库，避免与其他 Linphone 客户端共享 schema。
VOIPD_HOME="$SESSION_DIR/voipd-home"
mkdir -p "$VOIPD_HOME/.local/share/linphone" "$VOIPD_HOME/.config"
if ((LOG_TO_TERMINAL)); then
  HOME="$VOIPD_HOME" "$VOIPD_BIN" --config "$CONFIG" --data-dir "$SESSION_DIR/data" \
    > >(tee -a "$SESSION_DIR/voipd.log") 2>&1 &
else
  HOME="$VOIPD_HOME" "$VOIPD_BIN" --config "$CONFIG" --data-dir "$SESSION_DIR/data" \
    >"$SESSION_DIR/voipd.log" 2>&1 &
fi
VOIPD_PID=$!
READY=0
for _ in {1..50}; do
  if ! kill -0 "$VOIPD_PID" 2>/dev/null; then
    echo "voipd 启动失败，日志：$SESSION_DIR/voipd.log" >&2
    exit 1
  fi
  if gdbus call --session --dest org.example.Voip1 \
       --object-path /org/example/Voip1 \
       --method org.example.Voip1.GetSnapshot >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 0.1
done
if ((READY == 0)); then
  echo "voipd D-Bus 就绪超时，日志：$SESSION_DIR/voipd.log" >&2
  exit 1
fi

echo "[voip] 启动窗口；关闭窗口将停止全部相关进程"
if ((LOG_TO_TERMINAL)); then
  VOIP_LOG=1 python3 "$UI_SCRIPT" > >(tee -a "$SESSION_DIR/ui.log") 2>&1 &
else
  python3 "$UI_SCRIPT" >"$SESSION_DIR/ui.log" 2>&1 &
fi
UI_PID=$!
wait "$UI_PID"
UI_STATUS=$?
UI_PID=""
exit "$UI_STATUS"
