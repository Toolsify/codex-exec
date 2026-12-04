# cxe

[English](README.md)

从 Claude Code 后台运行 codex exec。CLI 包装器和 Claude Code 插件均支持按次选择模型、推理强度和沙箱。

可执行文件名为 `cxe`，以避开 `alias cx=codex` 等 shell 别名。配置使用 `cx` 命名。

## 安装

`cxe` 使用 `/usr/bin/perl` 及其核心模块。请将 Codex CLI 放入 PATH。插件还需要 Claude Code。

**Claude Code 插件**

```sh
claude plugin marketplace add Toolsify/codex-exec
claude plugin install cxe@codex-exec
```

**终端 CLI**

克隆仓库后，在仓库根目录运行以下命令。

```sh
./install.sh --dry-run
./install.sh
```

安装器将 `~/.local/bin/cxe` 软链到当前检出的仓库。请保留该仓库，并将 `~/.local/bin` 加入 PATH。

## 用法

```sh
cxe --dry-run -m example-model -e ultra --tier default '检查参数'
cxe --sandbox ro --task-file brief.md -- --add-dir "/tmp/my project"
printf '%s\n' '审查重试逻辑' | cxe --sandbox ro
```

在 Claude Code 中手动调用 `/cxe:cxe` 命令。

```text
/cxe:cxe --sandbox ro 审查重试逻辑
/cxe:cxe --sandbox ro --task-file brief.md
```

该命令启动一次后台 Bash 任务。运行成功后，Claude 审查改动。正文中含有 Claude Code 模板变量时，请用 `--task-file` 保留原文。

## 流水线 Skill

用 `/cxe:cxe` 一次启动任务，并在任务完成后让 Claude 审查 diff。需要书面 brief、按明确标准验收、以及推送前单独审批时，使用三个流水线 Skill。

```text
请求 → /cxe:task-run → 运行产物 → /cxe:task-accept（自动）
PASS（对应提交 SHA）→ /cxe:task-publish → 用户明确放行 → 推送 → 核对远端
```

- `/cxe:task-run <请求>` 记录基线、编写 brief，并通过一次后台 Bash 调用启动 Codex。交接时提供实际运行目录、退出码及末条消息的摘要。运行通过完成条件检查后，会自动接着执行 `/cxe:task-accept`。
- `/cxe:task-accept` 对照基线检查候选结果，并独立验证 brief 中的验收标准。结论为 `PASS`、`NEEDS_FIX` 或 `BLOCKED`。范围内的问题最多交给 Codex 补修一轮，使用新的运行目录。在 `NEEDS_FIX` 的情况下，若补修后仍有阻塞点，或 Codex 明确表示无法解决某个阻塞点，Claude 会接手一次，只修复 brief 允许路径内已确认的阻塞点。它会在 Git 中创建独立的本地提交，重跑验收检查，并在报告里标明由 Claude 接手。
- `/cxe:task-publish` 只能手动调用。它核对已验收的提交和远端，然后给出发布请求，注明候选提交、远端、完整目标 ref、预期的远端旧 SHA、提交列表，以及已知的 CI 或部署触发条件。用户明确批准这份请求后，才执行普通的快进推送。该 Skill 只预批准 `Read`、`Glob`、`Grep` 和少量 Git 检查类命令模式（`status`、`log`、`diff`、`show`、`rev-parse`、`ls-remote`、`merge-base`、`cat-file`、`remote -v`、`remote get-url`、`config --get` 和 `config --get-all`），`git push` 交由 Claude Code 自己的权限提示在发布请求获批后进行第二次确认（若你自己的设置或权限模式已放行 `git push`，则不会出现该提示）。推送后核对目标 SHA，CI 状态在可查时单独报告。

`task-run` 和 `task-accept` 也可由模型在请求符合其描述时自动调用。两者都预批准 `Read`、`Glob`、`Grep` 和不限命令的 `Bash`。在这两个 Skill 中，不改仓库代码、不暂存、不提交、未经明确放行不推送，靠的是 Skill 正文的指令约束，而不是权限提示。接手时，Skill 要求 Claude 只能用 `Edit` 和 `Write` 修改文件。两个 Skill 都没有预批准这两种工具，使用时遵循你自己的权限设置。使用这两种工具的要求和禁止推送的规则都依赖 Skill 正文。不限命令的 `Bash` 已预批准，仍可在没有权限提示的情况下修改文件或提交。

各项外部操作都要分别取得明确放行，包括推送、强制推送、改写历史、安装或更新插件或 marketplace，以及线上变更。验收通过或计划中的描述都不构成授权。强制推送、改写历史、插件相关操作和线上变更需要另走流程。若保护分支要求 PR，则按需分别授权创建 PR、合并和部署。

第一版只包含 Skill，没有 Workflow、常驻 runner、hooks 或 Actions。Workflow subagent 不适合托管耗时 20–30 分钟的 Codex 任务。后台通知只提醒你检查运行状态。确认完成需同时满足 `cxe` 已退出、`exit.code` 为 `0`、`last.txt` 非空，并且能从 `events.jsonl` 解析出 `turn.completed` 事件。

## 选项

| 选项 | 效果 |
| --- | --- |
| `-m, --model MODEL` | 向 Codex 传递 `-m MODEL`。 |
| `-e, --effort EFFORT` | 传递 `-c model_reasoning_effort=EFFORT`。 |
| `--tier TIER`、`--fast` | 原样传递 `-c service_tier=TIER`，包括 `default`。`--fast` 传递 `fast`。 |
| `--sandbox yolo\|ws\|ro` | 分别传递 `--dangerously-bypass-approvals-and-sandbox`、`-s workspace-write` 或 `-s read-only`。 |
| `-C, --cd DIR` | 在 `DIR` 下运行 Codex，并通过 `-C` 传递该目录。 |
| `--out-dir DIR` | 设置产物目录。使用新路径或空目录，或将现有非空目录的权限设为 `0700`。`cxe` 会将空目录的权限设为 `0700`，以保护正文。已含保留产物文件名的目录，无论权限如何都会被拒绝。 |
| `--task-file FILE`、位置文字或 stdin | 三选一。包装器用一个空格连接位置文字，逐字节保留文件或 stdin。空正文或仅含空格、Tab、CR 和 LF 的正文退出 64。 |
| `-- 原生参数…` | 原样保序传递参数，放在指定 stdin 的末尾 `-` 之前。 |
| `--dry-run` | 逐行打印参数并退出，不创建产物或启动 Codex。 |
| `-h, --help` | 显示用法。 |

在 Git 仓库之外，`cxe` 会自动添加 `--skip-git-repo-check`，并在 stderr 打印提示。如果已经在 `--` 之后传入该参数，则不再添加或提示。它从 `--cd` 指定的目录（未指定时用当前目录）逐级向上查找 `.git` 目录或文件。`--` 之后的原生 `-C` 不参与这项检测。`--dry-run` 输出和 `cmd.txt` 都会显示最终参数。这个参数只跳过 Codex 的仓库信任检查，沙箱模式仍由 `--sandbox` 决定。非 Git 目录没有 Git diff，验收时可使用基线文件清单和校验和。

## 默认值与优先级

模型、推理强度、tier 和沙箱使用同一套冲突规则。

1. 包装器 CLI 选项与原生参数同时指定同类设置时，`cxe` 报错并点名双方，在创建产物前退出 64。
2. 显式的包装器 CLI 选项覆盖环境和文件默认值。
3. 原生参数覆盖同类的环境变量或文件默认值。`cxe` 针对每个被覆盖的默认值向 stderr 打印一行提示。
4. 环境变量覆盖默认文件。空的环境变量会屏蔽文件中的值。
5. 所有来源均无值时，由 Codex 决定该设置。

默认文件路径是 `~/.config/cx/defaults.env`，可以用 `CX_CONFIG` 覆盖。文件读取字面量 `KEY=VALUE` 行，支持 `CX_MODEL`、`CX_EFFORT`、`CX_TIER`、`CX_SANDBOX` 和 `CX_OUT_ROOT`。复制 [defaults.env.example](defaults.env.example) 并取消所需设置的注释。仅在明确可信任任务和工作目录时启用 `yolo`。它会关闭沙箱和审批。

## 产物

每次运行写入 `~/.cache/cx/runs/YYYYmmdd-HHMMSS-PID/`。用 `CX_OUT_ROOT` 更改根路径，或用 `--out-dir` 指定完整路径。

| 文件 | 内容 |
| --- | --- |
| `task.md` | 通过 stdin 发送给 Codex 的正文。 |
| `cmd.txt` | Codex 参数，每行一项。正文保存在 `task.md`。 |
| `events.jsonl` | Codex 的 JSONL 格式 stdout。 |
| `last.txt` | Codex 的末条消息。 |
| `stderr.log` | Codex 的 stderr。 |
| `exit.code` | 包装器的数字退出码。 |

运行目录权限为 `0700`，文件权限为 `0600`。存在同名保留产物时，运行会停止。包装器在 stderr 报告目录和退出码。stdout 是终端时，还会在 stdout 打印末条消息。

报告非零运行退出码（包括取消）后，`cxe` 会将 `stderr.log` 末尾最多 10 行、2048 字节的内容输出到 stderr。它会替换不安全的字符，标记截断，并在日志为空或不可读时提示查看 `events.jsonl`。

## 信号与退出码

`cxe` 始终接管 TERM。它也接管 HUP、INT 和 QUIT，但会保留继承的忽略设置，例如 `nohup` 忽略的 HUP。包装器向 Codex 进程组转发每类信号至多一次。首次取消两秒后，若 Codex 仍在运行，包装器向进程组发送 KILL。取消后，Codex 进程一退出，包装器就会在收尾前杀掉该组内仍存活的进程。收尾阶段到达的取消信号不会改变已确定的退出码。

守护进程是 Codex 进程组的组长，因此组 ID 就是守护进程的 PID。Codex 运行时，守护进程阻塞在管道上。如果包装器在发出完成标记前死亡，包括被 SIGKILL 或因内存不足而被杀，内核会关闭管道，守护进程随即向进程组发送 TERM。两秒后，它向整个组发送 KILL，包括自身。若包装器在记录退出状态前被杀，`exit.code` 为空或不存在。Codex 未经取消即结束时，组内后台进程可以继续运行。如果守护进程本身被 SIGKILL（包括对整组执行 `kill -9 -<pgid>`），守护清理便无法运行。

多个类型同时挂起时，内核只报告信号集合，不提供到达顺序。`cxe` 按 HUP、INT、QUIT、TERM 的顺序处理该集合。

| 情况 | 退出码 |
| --- | --- |
| Codex 正常退出 | Codex 的退出码。 |
| 转发取消信号后 Codex 正常退出 | 按首个取消信号返回 HUP 129、INT 130、QUIT 131 或 TERM 143。 |
| Codex 被信号终止 | 128 加终止信号编号，包括 KILL 对应的 137。 |
| 用法错误或空正文 | 64。 |
| 包装器 I/O 或启动失败 | 74。 |
| 找不到 Codex 可执行文件 | 127。 |

## 已知边界

- 杀掉守护进程自身或向整个进程组发送 SIGKILL 会使守护清理失效。离开进程组的后代不在组清理范围内，例如调用 `setsid` 的后代。
- 启动阶段的取消信号可能在包装器创建运行目录之前就结束进程。
- 原生 `-p` 或 `--profile` 可以选用包含 `sandbox_mode` 的 profile。包装器交由 Codex 读取 profile。若默认文件启用了 `CX_SANDBOX=yolo`，`-- -p safe` 下该包装器选项仍然生效。包装器将 `--sandbox ro` 和 `--sandbox ws` 分别转换为 `-s read-only` 和 `-s workspace-write`。
- 冲突检测识别 Codex CLI 0.172.0 中的带值选项，以及包括 `--yolo` 在内的一组已知别名和隐藏选项。未知选项视为无值，其后的参数仍会参与冲突检测。
- macOS 可能在未来版本中移除自带的 Perl，届时包装器需要迁移。

## 测试

在检出的仓库中运行测试。

```sh
sh tests/run.sh
```

测试使用临时 HOME，把 `tests/fake-codex` 复制为名为 `codex` 的可执行文件并置于 PATH 首位。短时风暴测试覆盖零间隔 TERM、零间隔混合信号、开始创建产物后的随机延迟单信号，以及从进程创建起持续投递 TERM。最后一种情形下，测试以继承的 TERM 忽略设置启动包装器，直到 `cxe` 接管该信号。测试套件还在包装器启动阶段及开始创建产物后随机延时，向包装器发送 SIGKILL，随后检查是否有残留进程。

设置 `CXE_STORM_ROUNDS` 可增加取消信号风暴和 `kill9` 启动风暴的轮数。

```sh
CXE_STORM_ROUNDS=20000 sh tests/run.sh
```

若只运行 `kill9` 模式，请传入包装器路径和轮数。

```sh
/usr/bin/perl tests/storm.pl bin/cxe 100 kill9
```

`kill9-started` 从创建产物时开始随机延时。`kill9-ready` 在假 CLI 及其孙进程就绪后发送 SIGKILL。

## 验证状态

**已用假 Codex 验证。** 参数处理、默认值与冲突、正文原始字节、产物权限、退出码、终端输出、进程组取消，以及 SIGKILL 后的守护清理。套件使用临时 HOME 测试安装器，并检查插件清单、命令文本和可执行文件模式。在 macOS 上，金丝雀测试确认测试沙箱会拒绝向临时 HOME 之外写入。

离线 `claude plugin validate` 检查在临时副本上通过，并对省略版本和缺少目录图标给出提示。

终端安装将 `cxe` 链接到检出的仓库。`command -v cxe` 可以找到它，`cxe --dry-run` 正常运行。Claude Code 已安装并启用 `cxe@codex-exec`，其插件缓存保留了 `bin/cxe` 的可执行位。

Tier 探测使用 Codex CLI 0.172.0 和 `gpt-6.2-sol`。

| Tier | 服务端接受情况 |
| --- | --- |
| `fast` | 已接受。 |
| `default` | 已接受。 |
| `ultrafast` | 请求流程接受。客户端为 `gpt-6.2-sol` 省略了该 tier。 |

**未用真实客户端验证。** `default` 能否覆盖全局 `fast` 设置、`/cxe:cxe` 和流水线 Skill 的交互，以及插件的 `bin/` 目录是否在普通和后台 Bash 调用的 PATH 中。

## 许可证

[MIT](LICENSE) © 2026 Toolsify.
