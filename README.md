# cxe

[简体中文](README.zh-CN.md)

Run codex exec from Claude Code in the background — a CLI wrapper and a Claude Code plugin with per-run model, effort and sandbox control.

The executable is named `cxe` to avoid shell aliases such as `alias cx=codex`. Configuration uses the `cx` name.

## Install

`cxe` uses `/usr/bin/perl` and its core modules. Put the Codex CLI on your PATH. The plugin also requires Claude Code.

**Claude Code plugin**

```sh
claude plugin marketplace add Toolsify/codex-exec
claude plugin install cxe@codex-exec
```

**Terminal CLI**

Clone the repository and run these commands from its root.

```sh
./install.sh --dry-run
./install.sh
```

The installer links `~/.local/bin/cxe` to this checkout. Keep the checkout and add `~/.local/bin` to your PATH.

## Usage

```sh
cxe --dry-run -m example-model -e ultra --tier default 'Check the arguments'
cxe --sandbox ro --task-file brief.md -- --add-dir "/tmp/my project"
printf '%s\n' 'Review the retry logic' | cxe --sandbox ro
```

Invoke the `/cxe:cxe` command manually in Claude Code.

```text
/cxe:cxe --sandbox ro Review the retry logic
/cxe:cxe --sandbox ro --task-file brief.md
```

The command starts one background Bash task. After a successful run, Claude reviews the changes. Use `--task-file` to preserve text that contains Claude Code template variables.

## Pipeline skills

Use `/cxe:cxe` to start one task and have Claude review its diff when it finishes. Use the three pipeline skills when you want a written brief, acceptance against explicit criteria, and a separate approval step before pushing.

```text
Request → /cxe:task-run → run artifacts → /cxe:task-accept (automatic)
PASS (commit SHA) → /cxe:task-publish → explicit user approval → push → verify remote
```

- `/cxe:task-run <request>` captures a baseline, writes a brief, and starts Codex once in a background Bash call. It hands off the actual run directory, exit code, and a summary of the last message. After the run passes its completion checks, it starts `/cxe:task-accept` automatically.
- `/cxe:task-accept` compares the candidate with the baseline and independently checks the brief's acceptance criteria. It reports `PASS`, `NEEDS_FIX`, or `BLOCKED`. A fix within scope can go back to Codex once in a new run. On `NEEDS_FIX`, if blockers remain after that run or Codex explicitly reports it cannot resolve one, Claude takes over once and fixes only confirmed blockers within the brief's allowed paths. It makes a separate local commit in Git, reruns the acceptance checks, and labels the report as a Claude takeover.
- `/cxe:task-publish` is manual only. It verifies the accepted commit and remote, then presents a publish request identifying the candidate, remote, full destination ref, expected old SHA, commits, and any known CI or deployment triggers. Only explicit approval of that request permits a regular fast-forward push. The skill pre-approves only `Read`, `Glob`, `Grep`, and a small set of Git inspection command patterns (`status`, `log`, `diff`, `show`, `rev-parse`, `ls-remote`, `merge-base`, `cat-file`, `remote -v`, `remote get-url`, `config --get`, and `config --get-all`) and leaves `git push` to Claude Code's own permission prompt as a second confirmation after approval of the publish request (the prompt does not appear if your own settings or permission mode already allow `git push`). The skill verifies the destination SHA after pushing and reports CI status separately when available.

The `task-run` and `task-accept` skills can also be started by the model when a request matches their descriptions. Both pre-approve `Read`, `Glob`, `Grep`, and unrestricted `Bash`. In these two skills, the rules against editing repository code, staging, committing, or pushing without explicit approval are instructions in the skill text, not permission prompts. For the takeover, the skill instructs Claude to edit files only with `Edit` and `Write`. Both tools follow your permission settings because neither skill pre-approves them. The required use of these tools and the rules against pushing rely on the skill text. Unrestricted `Bash` is pre-approved and can still edit files or commit without a prompt.

Give separate explicit approval for each external action, including pushes, force-pushes, history rewrites, plugin or marketplace installation or updates, and production changes. A passing acceptance report or a plan grants no approval. Force-pushes, history rewrites, plugin changes, and production changes require a separate process. If a protected branch requires a pull request, authorize PR creation, merge, and deployment separately as needed.

This first release consists of skills. It has no Workflow, persistent runner, hooks, or Actions. Workflow subagents are unsuitable for hosting 20–30 minute Codex tasks. A background notification is a reminder to check the run. Completion requires `cxe` to exit, `exit.code` to contain `0`, `last.txt` to be nonempty, and `events.jsonl` to contain a parsed `turn.completed` event.

## Options

| Option | Effect |
| --- | --- |
| `-m, --model MODEL` | Passes `-m MODEL` to Codex. |
| `-e, --effort EFFORT` | Passes `-c model_reasoning_effort=EFFORT`. |
| `--tier TIER`, `--fast` | Passes `-c service_tier=TIER` as given, including `default`. `--fast` passes `fast`. |
| `--sandbox yolo\|ws\|ro` | Passes `--dangerously-bypass-approvals-and-sandbox`, `-s workspace-write`, or `-s read-only`, respectively. |
| `-C, --cd DIR` | Runs Codex in `DIR` and passes it via `-C`. |
| `--out-dir DIR` | Sets the artifact directory. Use a new path or an empty directory, or set an existing nonempty directory to mode `0700`. `cxe` sets empty directories to `0700` to keep prompts private. A directory that already contains a reserved artifact name is rejected regardless of mode. |
| `--task-file FILE`, task words, or stdin | Supply one source. The wrapper joins task words with one space and preserves every byte of a file or stdin. An empty prompt or a prompt made up entirely of spaces, tabs, CR and LF exits 64. |
| `-- native args…` | Passes the arguments as given, in order, before the final `-` that selects stdin. |
| `--dry-run` | Prints one argument per line and exits before creating artifacts or starting Codex. |
| `-h, --help` | Shows usage. |

Outside a Git repository, `cxe` adds `--skip-git-repo-check` and prints a notice on stderr unless you already pass the flag after `--`. It looks for a `.git` directory or file from `--cd` (or the current directory) up through its ancestors. A native `-C` after `--` is not part of this check. The final arguments appear in both `--dry-run` output and `cmd.txt`. The flag only skips Codex's repository trust check. `--sandbox` still controls sandbox mode. In a non-Git directory, use a baseline file list and checksums for acceptance because there is no Git diff.

## Defaults & precedence

The wrapper uses the same conflict policy for model, effort, tier and sandbox.

1. A wrapper CLI option and a native argument in the same category conflict. `cxe` names both in its error message and exits 64 before creating artifacts.
2. An explicit wrapper CLI option overrides environment and file defaults.
3. A native argument overrides an environment or file default in its category. `cxe` prints one notice on stderr for each overridden default.
4. An environment variable overrides the defaults file. An empty environment value suppresses the file value.
5. With no value from any source, `cxe` leaves the setting to Codex.

Set `CX_CONFIG` to override the defaults file path, which is `~/.config/cx/defaults.env`. The file accepts literal `KEY=VALUE` lines for `CX_MODEL`, `CX_EFFORT`, `CX_TIER`, `CX_SANDBOX` and `CX_OUT_ROOT`. Copy [defaults.env.example](defaults.env.example) and uncomment the settings you want. Only enable `yolo` when you explicitly trust the task and working directory. It disables sandboxing and approvals.

## Artifacts

Each run writes to `~/.cache/cx/runs/YYYYmmdd-HHMMSS-PID/`. Set `CX_OUT_ROOT` to change the root or `--out-dir` to set the entire path.

| File | Contents |
| --- | --- |
| `task.md` | The prompt sent to Codex on stdin. |
| `cmd.txt` | Codex arguments, one per line, with the prompt body kept in `task.md`. |
| `events.jsonl` | Codex stdout in JSONL format. |
| `last.txt` | The last Codex message. |
| `stderr.log` | Codex stderr. |
| `exit.code` | The wrapper's numeric exit code. |

The run directory uses mode `0700` and the files use `0600`. An existing artifact with a reserved name causes the run to stop. The wrapper reports the directory and exit code on stderr, and prints the last message on stdout when stdout is a terminal.

After reporting a nonzero run status, including cancellation, `cxe` displays up to 10 lines and 2048 bytes from the end of `stderr.log` on stderr. It replaces unsafe characters, marks truncation, and points to `events.jsonl` if the log is empty or unreadable.

## Signals & exit codes

`cxe` always handles TERM. It also handles HUP, INT and QUIT unless it inherited the signal as ignored, as with HUP under `nohup`. The wrapper forwards each signal type at most once to the Codex process group. If Codex is still running two seconds after the first cancellation, the wrapper sends KILL to the group. After the canceled Codex process exits, the wrapper kills any remaining group members before finalizing artifacts. Late cancellation signals leave the selected exit code intact during finalization.

A guardian leads the Codex process group, so the group ID is the guardian's PID. The guardian blocks on a pipe while Codex runs. If the wrapper dies before signaling completion, including from SIGKILL or an out-of-memory kill, the kernel closes the pipe and the guardian sends TERM to the group. Two seconds later it sends KILL to the group, including itself. `exit.code` is empty or absent if the wrapper is killed before recording a status. When Codex finishes without cancellation, background group members can continue running. The guardian cannot run cleanup if it is itself killed with SIGKILL, including by `kill -9 -<pgid>`.

When several types are pending together, the kernel reports a set with no arrival order. `cxe` processes that set in HUP, INT, QUIT, TERM order.

| Outcome | Exit code |
| --- | --- |
| Codex exits normally | Codex's exit code. |
| Codex exits normally after a cancellation was forwarded | 129 for HUP, 130 for INT, 131 for QUIT, or 143 for TERM, according to the first cancellation. |
| Codex is terminated by a signal | 128 plus the terminating signal number, including 137 for KILL. |
| Invalid usage or empty prompt | 64. |
| Wrapper I/O or startup failure | 74. |
| Codex executable missing | 127. |

## Known boundaries

- Killing the guardian itself or sending SIGKILL to the whole process group prevents guardian cleanup. Descendants that leave the group, for example by calling `setsid`, are outside the group's cleanup.
- A cancellation during process startup can terminate the wrapper before it creates a run directory.
- A native `-p` or `--profile` can select a profile containing `sandbox_mode`. The wrapper leaves profiles to Codex. If you enable `CX_SANDBOX=yolo` in your defaults, `-- -p safe` still leaves that wrapper option in effect. The wrapper translates `--sandbox ro` and `--sandbox ws` into `-s read-only` and `-s workspace-write`.
- Conflict detection recognizes the value-taking options from Codex CLI 0.172.0 and a known set of aliases and hidden options, including `--yolo`. An unknown option is treated as taking no value, so the next argument still participates in conflict detection.
- macOS may remove its bundled Perl in a future release. The wrapper will need to migrate if that happens.

## Testing

Run the suite from the checkout.

```sh
sh tests/run.sh
```

The suite puts an executable copy of `tests/fake-codex` named `codex` first on PATH and uses a temporary HOME. The short storm test covers zero-gap TERM and mixed-signal floods, individual signals at random delays after artifact creation starts, and TERM flooding from process creation. For the last case, the test starts the wrapper with TERM ignored until `cxe` takes over the signal. The suite also sends SIGKILL to the wrapper at random delays during startup and after artifact creation starts, then checks for surviving processes.

Set `CXE_STORM_ROUNDS` to increase the rounds for the cancellation storm and the `kill9` startup storm.

```sh
CXE_STORM_ROUNDS=20000 sh tests/run.sh
```

To run only the `kill9` mode, pass the wrapper path and number of rounds.

```sh
/usr/bin/perl tests/storm.pl bin/cxe 100 kill9
```

Use `kill9-started` to start the random delay at artifact creation, or `kill9-ready` to send SIGKILL after the fake CLI and its grandchild are ready.

## Verification status

**Verified with fake Codex.** Argument handling, defaults and conflicts, prompt bytes, artifact permissions, exit codes, terminal output, process-group cancellation, and guardian cleanup after SIGKILL. The suite exercises the installer with a temporary HOME and checks plugin manifests, command text, and executable file modes. On macOS, a canary checks that the test sandbox denies writes outside that HOME.

The offline `claude plugin validate` check passed on a temporary copy. It reported the omitted version and missing catalog icon as warnings.

The terminal install linked `cxe` to the checkout. `command -v cxe` found it and `cxe --dry-run` worked. Claude Code installed and enabled `cxe@codex-exec`. The Claude Code plugin cache preserved the executable mode of `bin/cxe`.

Tier probes used Codex CLI 0.172.0 with `gpt-6.2-sol`.

| Tier | Service acceptance |
| --- | --- |
| `fast` | Accepted. |
| `default` | Accepted. |
| `ultrafast` | Accepted by the request path. The client omitted the tier for `gpt-6.2-sol`. |

**Unverified with the real clients.** Whether `default` overrides a global `fast` setting, the `/cxe:cxe` and pipeline skill interactions, and whether the plugin's `bin/` directory appears on PATH in both regular and background Bash calls.

## License

[MIT](LICENSE) © 2026 Toolsify.
