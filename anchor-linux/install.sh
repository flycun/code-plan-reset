#!/usr/bin/env bash
# 部署 GLM 锚定 systemd timer（Ubuntu 24，用户 ubuntu）
# 用法：sudo ./install.sh
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="/home/ubuntu/anchor-linux"
UNIT_DIR="/etc/systemd/system"
RUN_USER="ubuntu"

if [[ "$EUID" -ne 0 ]]; then
  echo "请用 sudo 运行：sudo $0" >&2
  exit 1
fi
if ! id "$RUN_USER" >/dev/null 2>&1; then
  echo "用户 $RUN_USER 不存在" >&2
  exit 1
fi

# 校验 config.env（允许仓库目录里已有，或目标目录里已有）
if [[ -f "$SRC_DIR/config.env" ]]; then
  CONFIG_SRC="$SRC_DIR/config.env"
elif [[ -f "$TARGET_DIR/config.env" ]]; then
  CONFIG_SRC="$TARGET_DIR/config.env"
else
  echo "缺少 config.env：请先 cp config.env.example config.env 并填写 PI_BIN/PI_PROVIDER/PI_MODEL" >&2
  exit 1
fi

(
  set -a
  # shellcheck disable=SC1090
  . "$CONFIG_SRC"
  set +a
  for var in PI_BIN PI_PROVIDER PI_MODEL; do
    if [[ -z "${!var:-}" ]]; then
      echo "config.env 缺少 $var" >&2
      exit 1
    fi
  done
  if [[ ! -x "$PI_BIN" ]]; then
    echo "PI_BIN 不可执行: $PI_BIN" >&2
    exit 1
  fi
)

# 安装运行脚本到固定路径（service 单元里写死 /home/ubuntu/anchor-linux）
install -d -o "$RUN_USER" -g "$RUN_USER" -m 755 "$TARGET_DIR"
if [[ "$SRC_DIR" != "$TARGET_DIR" ]]; then
  install -o "$RUN_USER" -g "$RUN_USER" -m 755 "$SRC_DIR/anchor.sh" "$TARGET_DIR/anchor.sh"
  install -o "$RUN_USER" -g "$RUN_USER" -m 644 "$SRC_DIR/config.env.example" "$TARGET_DIR/config.env.example"
  if [[ -f "$SRC_DIR/config.env" ]]; then
    install -o "$RUN_USER" -g "$RUN_USER" -m 600 "$SRC_DIR/config.env" "$TARGET_DIR/config.env"
  fi
fi
chown "$RUN_USER:$RUN_USER" "$TARGET_DIR/config.env"
chmod 600 "$TARGET_DIR/config.env"
if [[ ! -f "$TARGET_DIR/README.md" ]]; then
  install -o "$RUN_USER" -g "$RUN_USER" -m 644 "$SRC_DIR/README.md" "$TARGET_DIR/README.md" 2>/dev/null || true
fi

# 安装并启用 timer
install -m 644 "$SRC_DIR/glm-anchor@.service" "$UNIT_DIR/glm-anchor@.service"
install -m 644 "$SRC_DIR/glm-anchor-a.timer" "$UNIT_DIR/glm-anchor-a.timer"
install -m 644 "$SRC_DIR/glm-anchor-b.timer" "$UNIT_DIR/glm-anchor-b.timer"

systemctl daemon-reload
systemctl enable --now glm-anchor-a.timer glm-anchor-b.timer

echo
echo "== 已启用 timer =="
systemctl list-timers 'glm-anchor*' --all --no-pager
echo
echo "== 下次触发校验 =="
systemd-analyze calendar '*-*-* 06:00:00 Asia/Shanghai' | head -4
systemd-analyze calendar '*-*-* 11:10:00 Asia/Shanghai' | head -4
