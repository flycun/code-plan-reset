#!/usr/bin/env bash
# GLM Code Plan 窗口锚定：在公网 Linux 上用最小 pi 调用消耗一次套餐额度开窗。
#
# 用法：
#   anchor.sh a      # slot a：北京 06:00（UTC 22:00）锚定
#   anchor.sh b      # slot b：北京 11:10（UTC 03:10）锚定
#   anchor.sh test   # 立即做一次最小 pi 调用（不写 marker、不做时间判断），用于验证
#
# 行为：
#   - 锚点按 UTC 计算（a=22:00 UTC, b=03:10 UTC），与本机时区无关
#   - 早于锚点触发会 sleep 到锚点整点
#   - 迟到 <= 10 分钟立即执行；迟到 > 10 分钟跳过（避免 slot a 迟到侵占 slot b 窗口）
#   - 本地 marker 去重：~/.local/state/glm-anchor/<slot>-<北京日期>.done
#   - 只做最小调用（"Reply with exactly: ok"），不抓 Trending、不发邮件
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${ANCHOR_CONFIG:-$SCRIPT_DIR/config.env}"
STATE_DIR="${ANCHOR_STATE_DIR:-$HOME/.local/state/glm-anchor}"

slot="${1:-}"
case "$slot" in
  a|b|test) ;;
  *) echo "用法: $0 {a|b|test}" >&2; exit 2 ;;
esac

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "缺少配置文件: $CONFIG_FILE（请参考 config.env.example 创建）" >&2
  exit 2
fi
set -a
# shellcheck disable=SC1090
. "$CONFIG_FILE"
set +a

for var in PI_BIN PI_PROVIDER PI_MODEL; do
  if [[ -z "${!var:-}" ]]; then
    echo "config.env 缺少 $var" >&2
    exit 2
  fi
done
if [[ ! -x "$PI_BIN" ]]; then
  echo "PI_BIN 不可执行: $PI_BIN" >&2
  exit 2
fi

mkdir -p "$STATE_DIR"

log() {
  local msg
  msg="[$(date -u +%FT%TZ)] $*"
  echo "$msg"
  logger -t glm-anchor "$msg" 2>/dev/null || true
  echo "$msg" >> "$STATE_DIR/anchor.log"
}

# 最小调用：禁用扩展/skill/MCP/上下文文件，避免额外读取与副作用
run_pi() {
  local out rc=0
  if out=$("$PI_BIN" -p "Reply with exactly: ok" \
      --no-session \
      --no-tools \
      --no-extensions \
      --no-skills \
      --no-mcp \
      --no-context-files \
      --provider "$PI_PROVIDER" \
      --model "$PI_MODEL" \
      --mode text 2>&1); then
    rc=0
  else
    rc=$?
  fi
  if [[ "$rc" -eq 0 ]] && printf '%s\n' "$out" | grep -qE '^ok$'; then
    log "pi call OK slot=$slot provider=$PI_PROVIDER model=$PI_MODEL"
    return 0
  fi
  log "pi call FAILED slot=$slot rc=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-400)"
  return 1
}

# test：立即调用一次用于验证，不做时间判断、不写 marker
if [[ "$slot" == "test" ]]; then
  log "test mode: running minimal pi call now"
  if run_pi; then
    exit 0
  fi
  sleep 5
  run_pi
  exit $?
fi

case "$slot" in
  a) anchor_time="22:00:00" ;;  # UTC 22:00 = 北京 06:00
  b) anchor_time="03:10:00" ;;  # UTC 03:10 = 北京 11:10
esac

now=$(date -u +%s)
today=$(date -u +%Y-%m-%d)
target=$(date -u -d "$today $anchor_time" +%s)
diff=$((target - now))

if [[ "$diff" -gt 0 ]]; then
  if [[ "$diff" -le 600 ]]; then
    log "slot=$slot waiting ${diff}s until UTC $today $anchor_time"
    sleep "$diff"
    anchor_instant=$target
  else
    log "slot=$slot SKIP: too early (${diff}s before UTC $today $anchor_time)"
    exit 0
  fi
elif [[ "$diff" -lt -600 ]]; then
  log "slot=$slot SKIP: late by $(( -diff ))s (>600s) past UTC $today $anchor_time"
  exit 0
else
  log "slot=$slot late by $(( -diff ))s (<=600s), running now"
  anchor_instant=$target
fi

# 锚点对应的北京日期（不依赖系统时区数据库）
beijing_date=$(date -u -d "@$((anchor_instant + 28800))" +%Y-%m-%d)
marker="$STATE_DIR/$slot-$beijing_date.done"

if [[ -f "$marker" ]]; then
  log "slot=$slot already anchored ($beijing_date), skip"
  exit 0
fi

log "slot=$slot anchoring for Beijing date $beijing_date"

if ! run_pi; then
  log "slot=$slot retry once after 5s"
  sleep 5
  if ! run_pi; then
    log "slot=$slot anchor FAILED (no marker written)"
    exit 1
  fi
fi

{
  echo "anchored_at=$(date -u +%FT%TZ)"
  echo "slot=$slot"
  echo "provider=$PI_PROVIDER"
  echo "model=$PI_MODEL"
  echo "anchor_date=$beijing_date"
} > "$marker"
log "slot=$slot anchor done for $beijing_date"
