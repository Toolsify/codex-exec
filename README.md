# cxe

`cxe` 用本机的 `codex exec` 执行任务，通过 stdin 交付正文，并保存本次运行的记录。wrapper 只用 macOS 系统 Perl 和核心模块。

```sh
bin/cxe --dry-run -m example-model -e ultra --tier default '检查参数'
bin/cxe --sandbox ro --task-file brief.md -- --add-dir "/tmp/my project"
```

| 选项 | 效果 |
|---|---|
| `-m, --model M` · `-e, --effort E` | 传 `-m M` 和 `-c model_reasoning_effort=E` |
| `--tier T` · `--fast` | 传 `-c service_tier=T`。`--fast` 取 `fast`，`--tier default` 显式覆盖全局加速 |
| `--sandbox yolo\|ws\|ro` | 分别传 `--dangerously-bypass-approvals-and-sandbox`、`-s workspace-write`、`-s read-only` |
| `-C, --cd DIR` · `--out-dir D` | 前者设置子进程工作目录并传 `-C`，后者指定产物目录 |
| `--task-file F` · 位置文字 · stdin | 三选一。多个位置参数以一个空格连接。文件和 stdin 保留全部字节 |
| `-- 原生参数…` · `--dry-run` · `-h, --help` | 原生参数保序放在最终的 `-` 前。dry-run 逐行打印 argv，help 显示用法 |

**默认值。** 模型、effort、tier 和沙箱依次取原生参数、wrapper 选项、环境变量、默认文件。均未设置时交给 Codex。文件路径为 `${CX_CONFIG:-$HOME/.config/cx/defaults.env}`。只读字面量 `KEY=VALUE`，可用键为 `CX_MODEL`、`CX_EFFORT`、`CX_TIER`、`CX_SANDBOX`、`CX_OUT_ROOT`。要启用个人预设，可将 `defaults.env.example` 复制到该路径。示例会默认启用 yolo。

**产物。** 默认目录为 `~/.cache/cx/runs/YYYYmmdd-HHMMSS-PID/`，可用 `CX_OUT_ROOT` 改根目录。每次保存 `task.md`、`cmd.txt`、`events.jsonl`、`last.txt`、`stderr.log`、`exit.code`。目录 0700，文件 0600，已有同名产物时退出。stderr 报告目录和退出码，仅在 stdout 是 TTY 时额外显示末条消息。

**安装。** `./install.sh --dry-run` 预览，`./install.sh` 创建 `~/.local/bin/cxe` 和 `~/.claude/commands/cxe.md` 两个软链。在 PATH 含 `~/.local/bin` 的 Claude Code 中手动输入 `/cxe 任务文字`，Codex 后台执行，Claude 审查改动。需精确保留 Claude 模板变量的任务请用 `--task-file`。[Claude Code 命令与调用控制](https://code.claude.com/docs/en/skills#control-who-invokes-a-skill)

## 已验证 / 未验证

- **[已验证]** `sh tests/run.sh` 通过 23 组假 Codex 命令检查及 1 组写入边界检查，覆盖 argv、stdin、配置优先级、产物、权限、退出码和信号。macOS 沙箱限制测试进程写入临时 HOME。真实 HOME 四目录快照中只有宿主 `~/.codex` 出现并发写入。安装器通过 dry-run 检查。
- **[已验证]** 本机 `codex-cli 0.172.0` 的三次 `Reply OK.` 探测均指定 `-s read-only`。其中 `default`、`ultrafast` 进入回合。隔离环境的模型请求均报 `unexpected status 401 Unauthorized: Missing bearer or basic authentication in header`。
- **[已验证]** 上述两个 rollout 位于临时 `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`。`type=event_msg`、`payload.type=thread_settings_applied` 的 `payload.thread_settings.service_tier` 分别为 `default`、`ultrafast`。`type=turn_context` 的 `payload.effort` 均为 `ultra`。
- **[未验证]** `fast` 的真实 exec 在受限写入环境中报 `Error: failed to initialize in-process app-server client: Operation not permitted (os error 1)`，未进入回合。三种 tier 的服务端履约和安装后的 Claude Code 交互均未实测。
