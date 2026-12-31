# Linux 主时钟：systemd timer 触发最小 pi 锚定

本目录用于在公网 Ubuntu 24（用户 `ubuntu`）上用 **systemd timer** 每天两次触发
**最小 pi 调用**（锚定 GLM Code Plan 的 5 小时窗口）。只负责消耗套餐额度开窗，
**不抓 Trending、不发邮件、不依赖 Cloudflare Worker / GitHub Actions**。

> 复杂任务（GitHub Trending 抓取 + 邮件）仍由仓库里的 GitHub Actions 负责，
> Actions + Cloudflare Worker 保留作为备份。

## 锚点与计时

| slot | 锚点（北京） | 锚点（UTC） | timer OnCalendar | 作用 |
|---|---|---|---|---|
| a | 06:00 | 22:00 | `*-*-* 06:00:00 Asia/Shanghai` | 开窗口 A（~06:00–11:00） |
| b | 11:10 | 03:10 | `*-*-* 11:10:00 Asia/Shanghai` | 开窗口 B（~11:10–16:10） |

行为（`anchor.sh`）：

- 锚点按 UTC 计算，与本机时区无关；早到则 `sleep` 到整点。
- 迟到 ≤ 10 分钟立即执行；迟到 > 10 分钟跳过并记日志（避免 slot a 迟到侵占 slot b 窗口）。
- 本地 marker 去重：`~/.local/state/glm-anchor/<slot>-<北京日期>.done`。
- 失败（退出码非 0 或输出无 `ok` 行）重试 1 次；失败不写 marker。
- 日志：`journalctl -t glm-anchor`，同时追加到 `~/.local/state/glm-anchor/anchor.log`。

## 部署步骤（Linux 上的 agent 按此执行）

### 1. 前置检查

```bash
id ubuntu
sudo -u ubuntu -i bash -lc 'which pi && pi --version'
sudo -u ubuntu -i bash -lc 'pi --list-models | grep -i glm'
sudo -u ubuntu -i bash -lc 'pi --help | grep -E -- "--(no-session|no-tools|no-extensions|no-skills|no-mcp|no-context-files|provider|model|mode)"'
systemd-analyze calendar '*-*-* 06:00:00 Asia/Shanghai'
systemd-analyze calendar '*-*-* 11:10:00 Asia/Shanghai'
```

确认 `pi` 的 GLM provider/model 名，以及 `--provider/--model/--mode` 与各 `--no-*` 参数在远端版本可用
（若参数名不同，先按 `pi --help` 调整 `anchor.sh` 的 `run_pi` 函数再继续）。

### 2. 拉取仓库

```bash
sudo -u ubuntu -i git clone https://github.com/flycun/code-plan-reset.git /home/ubuntu/code-plan-reset
# 若已存在：sudo -u ubuntu -i git -C /home/ubuntu/code-plan-reset pull --ff-only
cd /home/ubuntu/code-plan-reset/anchor-linux
```

### 3. 填写 config.env

```bash
cp config.env.example config.env
chmod 600 config.env
# 编辑 config.env：
#   PI_BIN=/usr/bin/pi          （用 which pi 的结果）
#   PI_PROVIDER=<GLM provider> （pi --list-models 中 GLM 的 provider，如 zai/智谱对应项）
#   PI_MODEL=<GLM model>        （如 glm-4.6；不要带 provider 前缀，若 pi 要求完整 ID 则以 --list-models 为准）
```

> `~/.pi` 里的 GLM 凭据保持由 `ubuntu` 用户持有，不要复制到别的用户；service 以 `ubuntu` 运行。
> 若 `pi` 依赖额外环境变量（如自定义 base URL），写进 `config.env`（脚本会 source 并 export），
> 或加到 service 的 `Environment=`。

### 4. （可选）验证一次最小 pi 调用

⚠️ **这一步会真实消耗一次 GLM 套餐额度**（并可能开启/占用当前 5h 窗口）。只在确认需要时执行：

```bash
sudo -u ubuntu -i /home/ubuntu/code-plan-reset/anchor-linux/anchor.sh test
```

期望输出包含 `pi call OK slot=test ...`。`test` 模式不写 marker、不做时间判断。

如果不希望额外消耗额度，可跳过本步，直接用后面的 `list-timers` 验证定时配置。

### 5. 安装并启用 systemd timer

```bash
cd /home/ubuntu/code-plan-reset/anchor-linux
sudo ./install.sh
```

`install.sh` 会：把 `anchor.sh` 与 `config.env` 安装到 `/home/ubuntu/anchor-linux`，
把 `glm-anchor@.service`、`glm-anchor-a.timer`、`glm-anchor-b.timer` 安装到
`/etc/systemd/system/`，`daemon-reload` 并 `enable --now` 两个 timer，最后打印
`systemctl list-timers 'glm-anchor*'` 与日历校验结果。

### 6. 验收

```bash
systemctl list-timers 'glm-anchor*' --all --no-pager
systemctl status glm-anchor-a.timer glm-anchor-b.timer --no-pager
systemd-analyze verify /etc/systemd/system/glm-anchor@.service
```

期望看到 `NEXT` 指向下一个北京 06:00 / 11:10（UTC 22:00 / 03:10）。
到点后查看：

```bash
journalctl -u glm-anchor@a -n 50 --no-pager
journalctl -t glm-anchor -n 50 --no-pager
ls -l /home/ubuntu/.local/state/glm-anchor/
cat /home/ubuntu/.local/state/glm-anchor/anchor.log
```

次日可在智谱控制台确认重置点 ≈ 06:00+5h（11:00）/ 11:10+5h（16:10）。
GitHub Actions 备份应继续按原逻辑运行（Trending 邮件仍由 slot a 发出）。

## 排查

- **timer 没触发**：`systemctl status glm-anchor-a.timer`、`journalctl -u glm-anchor@a -n 100`；
  确认系统时间与时区（`timedatectl`），`systemd-analyze calendar '*-*-* 06:00:00 Asia/Shanghai'` 是否有 Next。
- **pi 调用失败**：用 `ubuntu` 用户手动执行 `anchor.sh test` 看输出；检查 `config.env` 的
  `PI_BIN`/`PI_PROVIDER`/`PI_MODEL`、`~/.pi` 的 GLM 配置、以及 `ubuntu` 用户网络能否访问
  `open.bigmodel.cn`。service 环境固定 `HOME=/home/ubuntu`、`PATH=...`，不读 `.bashrc`。
- **日志里 `SKIP: late`**：机器挂起/关机导致错过 >10 分钟，本次故意不锚定（保护下一 slot 窗口）；
  需要补锚时由 Actions 备份或人工处理。
- **重复执行被跳过**：marker 已存在（按 slot + 北京日期）；需要重跑先删对应 marker。

## 回滚

```bash
sudo systemctl disable --now glm-anchor-a.timer glm-anchor-b.timer
sudo rm -f /etc/systemd/system/glm-anchor@.service /etc/systemd/system/glm-anchor-a.timer /etc/systemd/system/glm-anchor-b.timer
sudo systemctl daemon-reload
```

回滚后 Actions + Worker 继续按原方案工作。
