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

Invoke the plugin manually in Claude Code.

```text
/cxe:cxe --sandbox ro Review the retry logic
/cxe:cxe --sandbox ro --task-file brief.md
```

The command starts one background Bash task. After a successful run, Claude reviews the changes. Use `--task-file` to preserve text that contains Claude Code template variables.

## Options

| Option | Effect |
| --- | --- |
| `-m, --model MODEL` | Passes `-m MODEL` to Codex. |
| `-e, --effort EFFORT` | Passes `-c model_reasoning_effort=EFFORT`. |
| `--tier TIER`, `--fast` | Passes `-c service_tier=TIER` as given, including `default`. `--fast` passes `fast`. |
| `--sandbox yolo\|ws\|ro` | Passes `--dangerously-bypass-approvals-and-sandbox`, `-s workspace-write`, or `-s read-only`, respectively. |
| `-C, --cd DIR` | Runs Codex in `DIR` and passes it via `-C`. |
| `--out-dir DIR` | Sets the artifact directory. |
| `--task-file FILE`, task words, or stdin | Supply one source. The wrapper joins task words with one space and preserves every byte of a file or stdin. An empty prompt or a prompt made up entirely of spaces, tabs, CR and LF exits 64. |
| `-- native args…` | Passes the arguments as given, in order, before the final `-` that selects stdin. |
| `--dry-run` | Prints one argument per line and exits before creating artifacts or starting Codex. |
| `-h, --help` | Shows usage. |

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

## Signals & exit codes

`cxe` always handles TERM. It also handles HUP, INT and QUIT unless it inherited the signal as ignored, as with HUP under `nohup`. The wrapper forwards each signal type at most once to the Codex process group. If Codex is still running two seconds after the first cancellation, the wrapper sends KILL to the group. After a canceled leader finishes, the wrapper kills any remaining group members before finalizing artifacts. Late cancellation signals leave the selected exit code intact during finalization.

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

- SIGKILL sent to the wrapper itself bypasses its cleanup. If its Codex process group is still running, use `kill -- -<pgid>` with the verified group ID.
- A cancellation during process startup can terminate the wrapper before it creates a run directory.
- A native `-p` or `--profile` can select a profile containing `sandbox_mode`. The wrapper leaves profiles to Codex. If you enable `CX_SANDBOX=yolo` in your defaults, `-- -p safe` still leaves that wrapper option in effect. The wrapper translates `--sandbox ro` and `--sandbox ws` into `-s read-only` and `-s workspace-write`.
- Conflict detection recognizes the value-taking options from Codex CLI 0.172.0 and a known set of aliases and hidden options, including `--yolo`. An unknown option is treated as taking no value, so the next argument still participates in conflict detection.
- macOS may remove its bundled Perl in a future release. The wrapper will need to migrate if that happens.

## Testing

Run the suite from the checkout.

```sh
sh tests/run.sh
```

The suite puts an executable copy of `tests/fake-codex` named `codex` first on PATH and uses a temporary HOME. The short storm test covers zero-gap TERM and mixed-signal floods, individual signals at random delays after artifact creation starts, and TERM flooding from process creation. For the last case, the test starts the wrapper with TERM ignored until `cxe` takes over the signal.

Increase the number of storm rounds for a longer stress run.

```sh
CXE_STORM_ROUNDS=20000 sh tests/run.sh
```

## Verification status

**Verified with fake Codex.** Argument handling, defaults and conflicts, prompt bytes, artifact permissions, exit codes, terminal output, and process-group cancellation. The suite exercises the installer with a temporary HOME and checks plugin manifests, command text, and executable file modes. On macOS, a canary checks that the test sandbox denies writes outside that HOME.

The offline `claude plugin validate` check passed on a temporary copy. It reported the omitted version and missing catalog icon as warnings.

| Tier | Codex CLI 0.172.0 client check | Service acceptance |
| --- | --- | --- |
| `fast` | Unverified. A filesystem restriction prevented CLI initialization. | Unverified. |
| `default` | The client recorded `default` in its thread settings. | Unverified. The unauthenticated request returned HTTP 401. |
| `ultrafast` | The client recorded `ultrafast` in its thread settings. | Unverified. The unauthenticated request returned HTTP 401. |

**Unverified with the real clients.** Whether `default` overrides a global `fast` setting, the real `/cxe:cxe` interaction, whether the plugin loader preserves executable bits, and whether the plugin's `bin/` directory appears on PATH in both regular and background Bash calls.

## License

[MIT](LICENSE) © 2026 Toolsify.
