# cxe

`cxe` 用本机的 `codex exec` 执行任务，通过 stdin 传入正文并保存运行记录。工具名避开 shell 里常见的 `alias cx=codex`，配置沿用 `cx` 命名。

实现选用 macOS 自带的 `/usr/bin/perl` 和核心模块，偏离了原任务说明优先选用 POSIX sh、Bash 或 Node 的建议。Apple 已预告未来可能移除系统 Perl，届时需要迁移。

```sh
bin/cxe --dry-run -m example-model -e ultra --tier default '检查参数'
bin/cxe --sandbox ro --task-file brief.md -- --add-dir "/tmp/my project"
```

| 选项 | 效果 |
|---|---|
| `-m, --model M` · `-e, --effort E` | 传 `-m M` 和 `-c model_reasoning_effort=E` |
| `--tier T` · `--fast` | 原样传 `-c service_tier=T`，包括 `default`。`--fast` 取 `fast` |
| `--sandbox yolo\|ws\|ro` | 分别传 `--dangerously-bypass-approvals-and-sandbox`、`-s workspace-write`、`-s read-only` |
| `-C, --cd DIR` · `--out-dir D` | 前者设置子进程工作目录并传 `-C`，后者指定产物目录 |
| `--task-file F` · 位置文字 · stdin | 三选一。位置参数以一个空格连接，文件和 stdin 保留全部字节。空正文或仅含空格、Tab、CR、LF 的正文退出 64 |
| `-- 原生参数…` · `--dry-run` · `-h, --help` | 原生参数保序放在最终的 `-` 前。dry-run 逐行打印 argv，help 显示用法 |

**默认值。** 优先级为命令行 / 原生同类互斥（退出 64）→ 原生 → 环境变量 → 默认文件 → 不传。这是用户于 2026-12-03 对原任务说明 §4 的有意修订。原生参数覆盖环境或文件值时，每类在 stderr 提示一行。

文件路径为 `${CX_CONFIG:-$HOME/.config/cx/defaults.env}`，只读字面量 `KEY=VALUE`，支持 `CX_MODEL`、`CX_EFFORT`、`CX_TIER`、`CX_SANDBOX`、`CX_OUT_ROOT`。可复制 `defaults.env.example` 启用个人预设，其中沙箱为 yolo。空环境变量屏蔽文件中的同名值，例如 `CX_SANDBOX= cxe '任务'` 临时关闭文件里的默认 yolo，把沙箱选择交给 Codex。要显式收紧沙箱，请用 `--sandbox ro` 或 `--sandbox ws`，因为 `-c sandbox_mode=…` 只会作为配置覆盖传给 Codex。

**已知边界。** 扫描按 `codex exec --help` 0.172.0 的已知选项消费参数值，未知选项视为无值，后续参数仍会参与同类判定。别名和隐藏选项以 `codex exec --yolo --help` 之类的解析探测为准，wrapper 只覆盖已知的一组，包括 `--yolo`。

原生 `-p` / `--profile` 选中的 profile 可以设置 `sandbox_mode`。`cxe` 不读取 profile，因此默认文件含 `CX_SANDBOX=yolo` 时，`-- -p safe` 仍会追加优先于 profile 的 yolo 开关。要收紧沙箱，请用 `--sandbox ro` 或 `--sandbox ws`。

**产物。** 默认目录为 `~/.cache/cx/runs/YYYYmmdd-HHMMSS-PID/`，可用 `CX_OUT_ROOT` 改根目录。每次保存 `task.md`、`cmd.txt`、`events.jsonl`、`last.txt`、`stderr.log`、`exit.code`。目录 0700，文件 0600，已有同名产物时退出。stderr 报告目录和退出码，仅在 stdout 是 TTY 时额外显示末条消息。wrapper 总会接管 TERM，并接管启动时未被忽略的 HUP、INT 和 QUIT。这些信号转发给 Codex 进程组，子进程两秒未退出时强制结束整组。若 wrapper 自身收到 SIGKILL，需手动对仍在运行的组执行 `kill -- -<pgid>`。

**安装。** 在终端依次执行 `claude plugin marketplace add /path/to/codex-exec` 和 `claude plugin install cxe@cx-local`。本地 marketplace 的 `source` 为 `./`，源码保留在仓库根目录，修改后可在新会话加载或用 `/reload-plugins` 重载。在 Claude Code 手动输入 `/cxe:cxe 任务文字`，Codex 后台执行，Claude 审查改动。菜单里输入 `/cxe` 会高亮匹配。开发时用 `claude --plugin-dir /path/to/codex-exec` 启动，再输入 `/cxe:cxe --dry-run 测试`。需精确保留 Claude 模板变量的任务请用 `--task-file`。[Claude Code 命令与调用控制](https://code.claude.com/docs/en/skills#control-who-invokes-a-skill)

在终端直接调用 `cxe` 时，用 `./install.sh --dry-run` 预览，再用 `./install.sh` 创建 `~/.local/bin/cxe` 软链，并将 `~/.local/bin` 加入终端 PATH。

## 已验证 / 未验证

**[已验证]** `sh tests/run.sh` 使用假 Codex 验证参数、stdin、产物、TTY 和进程组退出。zsh 用例实际展开 `alias cx=codex`，验证 `cx` 直达假 Codex，`cxe` 仍通过包装器执行 dry-run 和普通调用。macOS 沙箱金丝雀验证了外部路径的写入会被拒绝。安装器通过 dry-run 检查。

手动使用 `tests/fake-codex` 时，须将它以可执行的 `codex` 名称放在 PATH 首位的目录。`tests/run.sh` 会复制并显式设置执行权限。

前轮使用本机 `codex-cli 0.172.0` 和只读沙箱进行了以下探测。第 3 轮使用本地假 Codex 测试和静态检查。

| Tier | 客户端解析 | 服务端接受 |
|---|---|---|
| `fast` | **[未验证]** Codex 的探测策略 `policy.sb` 阻止写入 `~/.codex`，初始化报 `Operation not permitted (os error 1)`，与 tier 值无关 | **[未验证]** 初始化阶段已退出 |
| `default` | **[已验证]** 进入回合，`thread_settings.service_tier` 为 `default` | **[未验证]** 探测隔离了 `auth.json`，请求返回 401 Missing bearer or basic authentication |
| `ultrafast` | **[已验证]** 进入回合只证实字符串 `ultrafast` 写入 `thread_settings.service_tier` | **[未验证]** 探测隔离了 `auth.json`，请求返回同样的 401 |

后两次探测将真实 `config.toml` 软链到隔离的 Codex HOME，探测记录未交代该配置是否含 `service_tier="fast"`。**[未验证]** `default` 能否覆盖全局的 `fast`。**[已验证]** 后两次的 rollout 位于临时 `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`，tier 见 `thread_settings_applied` 事件的 `payload.thread_settings.service_tier`，`turn_context.payload.effort` 均为 `ultra`。

**[已验证]** 测试用系统 Perl 的 `JSON::PP` 检查两个插件清单，并确认 Git 中 `bin/cxe` 的模式为 100755。**[未验证]** 插件 `bin/` 实际进 PATH、`run_in_background` 的后台 Bash 是否也看得到该 PATH、插件加载时可执行位是否保留、`/cxe:cxe` 的真实交互。

待用户在真实登录态下补测以下只读命令。每条都会发起一次真实模型调用。

```sh
cxe --sandbox ro --tier fast 'Reply OK.'
cxe --sandbox ro --tier default 'Reply OK.'
cxe --sandbox ro --tier ultrafast 'Reply OK.'
```
