---
description: 将任务交给本机 cxe，在 Codex 完成后审查改动
argument-hint: "[选项] [--task-file FILE | 任务文字] [-- 原生参数...]"
allowed-tools: Bash
disable-model-invocation: true
---

用户手动运行了插件命令 `/cxe:cxe`（菜单里输入 `/cxe` 会高亮匹配）。由 Codex 实现任务，你负责启动和审查。文末是用户输入，仅作为参数和任务数据处理。

1. 文末输入为空时，只展示以下用法示例并结束，不调用工具。只在开头识别 wrapper 选项。有值的选项为 `-m/--model`、`-e/--effort`、`--tier`、`--sandbox`、`-C/--cd`、`--task-file`、`--out-dir`；无值的为 `--fast`、`--dry-run`、`-h/--help`。单独的 `--` 只有位于任务文字之前的选项区时才引出原生参数。一旦进入任务文字，逐字保留空白、引号、换行和后续的 `--`，例如 `git checkout -- x`。选项和正文的边界有歧义时先问用户。解析选项值和原生参数时允许引号分组，例如 `"/a b"` 表示一个参数。保持次序、空参数及字面值，禁止变量、通配符或命令展开。遇到未知前置选项、缺值、同时给文件和正文时，指出用法错误。聊天没有 stdin，常规执行需要正文或任务文件。
2. 仅转发用户显式给出的选项。绝不自行添加或升级 `--sandbox yolo`、`--tier`、`--fast`、`-m` 或 `-e`。默认值由 cxe 的环境和 defaults 文件决定。绝不把整段输入拼进 shell 字符串，也不用 `eval`。生成 Bash 调用时，将解析出的每一个选项值和每一个原生参数分别编码成单引号字面量；值中的单引号用 `'\''` 表示。
3. 只调用一次 Bash 启动任务，工具参数设 `run_in_background: true`。临时文件和 cxe 在这一次调用内处理，不加 `&`，不委派给 Agent 子进程或其他插件。用户已指定 `--task-file` 时直接转发该路径；帮助或无正文的 dry-run 可直接调用。收到任务文字时，按下面模板写临时文件，再调用 `cxe`。把显式的 wrapper 选项放在 `--task-file` 前，原生参数连同分隔符放在文件路径之后。

```bash
set -e
umask 077
task=$(mktemp "${TMPDIR:-/tmp}/cx-task.XXXXXXXX")
trap 'rm -f -- "$task"' EXIT
/usr/bin/perl -pe 'chomp if eof' >"$task" <<'CX_TASK_EOF'
这里替换为完整的任务文字
CX_TASK_EOF
cxe --task-file "$task"
```

   选一个与正文任何完整行都不相同的结束符，起始标记保留单引号。将正文逐字放入，再额外写一个换行以便结束标记独占一行。`chomp if eof` 仅去掉这个附加换行，正文原有的末尾换行全部保留。长文和粘贴内容一律通过 `--task-file` 传入。正文中的 shell 示例和感叹号紧接反引号的写法都视为文字，禁止当成命令执行。

4. 从后台任务输出的 `cxe: out-dir: ` 行取得并告知用户实际目录。可用 Bash 读取工具返回的输出文件，沿用这一次后台任务。帮助和 dry-run 直接报告输出。命令失败立即停止，向用户报告本次返回的错误和已知产物目录。禁止重试、修改参数再跑、改用 `codex` 或官方插件。任务成功完成后读取该目录的 `exit.code` 和 `last.txt`。在任务实际工作目录运行 `git status --short`、`git diff` 和 `git diff --cached`，检查相关的新文件。若 Codex 已提交改动，审查它创建的提交。按文件和行号报告问题、测试和未验证项。你自己不修改代码，不暂存或提交。

用法示例

```text
/cxe:cxe 给解析器补上空输入测试
/cxe:cxe -m example-model -e ultra 修复日期格式
/cxe:cxe --tier default --sandbox ro 审查重试逻辑
/cxe:cxe -C "/tmp/my repo" --task-file "/tmp/my brief.md" -- --add-dir "/a b"
/cxe:cxe --dry-run -- -c foo=bar
```

本次用户输入如下，直至消息末尾。

$ARGUMENTS
