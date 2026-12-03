#!/bin/sh
set -eu
cxe=$1
fake=$HOME/fake
mkdir "$fake"
expected=$HOME/expected
stdout=$HOME/wrapper.out
stderr=$HOME/wrapper.err
count=0
run_id=0
new_run() {
    run_id=$((run_id + 1))
    out="$HOME/out $run_id"
}
run() {
    "$cxe" --out-dir "$out" "$@" >"$stdout" 2>"$stderr"
}
pass() {
    count=$((count + 1))
    echo "ok $count - $*"
}
fail() {
    echo "FAILED after $count completed checks: $*" >&2
    cat "$stderr" >&2
    exit 1
}
status_is() {
    want=$1
    shift
    code=0
    "$@" || code=$?
    test "$code" -eq "$want" || fail "expected exit $want, got $code"
}
args_are() {
    # Compare NUL-delimited bytes to catch altered argument boundaries (including LF).
    printf '%s\0' exec --json -o "$out/last.txt" "$@" - > "$expected"
    cmp "$expected" "$fake/argv" || fail 'fake codex argv mismatch'
    printf '%s\n' codex exec --json -o "$out/last.txt" "$@" - > "$expected"
    cmp "$expected" "$out/cmd.txt" || fail 'saved cmd.txt mismatch'
}

mkdir .git
git_skip=--skip-git-repo-check
git_notice='cxe: not inside a git repository; adding --skip-git-repo-check'

new_run
run 'minimal task'
args_are
if grep -Fq "$git_notice" "$stderr"; then fail 'Git directory emitted a skip notice'; fi
pass 'no wrapper settings are injected by default in a Git directory'

mkdir -p "$HOME/non-git" "$HOME/worktree/child" 'git child'
printf 'gitdir: elsewhere\n' > "$HOME/worktree/.git"
new_run
(cd "$HOME/non-git" && run task -- --add-dir 'native path')
args_are "$git_skip" --add-dir 'native path'
grep -Fxq "$git_notice" "$stderr" || fail 'missing non-Git notice for cwd'
new_run
run -C "$HOME/non-git" task
args_are -C "$HOME/non-git" "$git_skip"
grep -Fxq "$git_notice" "$stderr" || fail 'missing non-Git notice for -C'
pass 'plain cwd and -C outside Git add the flag to argv and cmd.txt'

new_run
run --cd "$HOME/worktree" task
args_are -C "$HOME/worktree"
if grep -Fq "$git_notice" "$stderr"; then fail 'Git file emitted a skip notice'; fi
new_run
(cd "$HOME/worktree/child" && run task)
args_are
new_run
run -C 'git child' task
args_are -C "$HOME/work/git child"
pass 'Git files and ancestor markers suppress the automatic flag'

new_run
run --cd "$HOME/non-git" task -- --add-dir 'native path' "$git_skip"
args_are -C "$HOME/non-git" --add-dir 'native path' "$git_skip"
if grep -Fq "$git_notice" "$stderr"; then fail 'explicit native flag emitted a skip notice'; fi
new_run
run -C "$HOME/non-git" task -- --add-dir "$git_skip"
args_are -C "$HOME/non-git" "$git_skip" --add-dir "$git_skip"
pass 'an explicit native flag is preserved and its spelling as an option value is ignored'

new_run
run --dry-run -C "$HOME/non-git" task
printf '%s\n' codex exec --json -o "$out/last.txt" -C "$HOME/non-git" "$git_skip" - > "$expected"
cmp "$expected" "$stdout" || fail 'non-Git dry-run argv mismatch'
printf '%s\n' "$git_notice" > "$expected"
cmp "$expected" "$stderr" || fail 'dry-run should print the non-Git notice only to stderr'
test ! -e "$out" || fail 'non-Git dry-run created artifacts'
pass 'non-Git dry-run stdout lists the final argv and stderr carries the notice'

new_run
for location in "$HOME/missing" "$HOME/worktree/.git"; do
    for option in -C --cd; do
        status_is 64 run "$option" "$location" task
        printf 'cxe: working directory must be a directory: %s\n' "$location" > "$expected"
        cmp "$expected" "$stderr" || fail 'wrong invalid working directory diagnostic'
        status_is 64 run --dry-run "$option" "$location" task
        cmp "$expected" "$stderr" || fail 'dry-run did not validate the working directory first'
        test ! -s "$stdout" && test ! -e "$out" || fail 'invalid cwd produced argv or artifacts'
    done
done
pass 'missing and non-directory cwd fail before Git detection'

new_run
run -m example-model -e unlisted --tier future --sandbox yolo task
args_are -m example-model -c model_reasoning_effort=unlisted -c service_tier=future --dangerously-bypass-approvals-and-sandbox
pass 'explicit model, effort, tier and yolo reach the fake CLI in full'

new_run
run --tier default task
args_are -c service_tier=default
new_run
run --fast --sandbox ws task
args_are -c service_tier=fast -s workspace-write
pass 'default tier, fast shorthand and workspace sandbox mapping'

mkdir -p "$HOME/.config/cx"
cat > "$HOME/.config/cx/defaults.env" <<'CONFIG'
# personal defaults

CX_MODEL=<model>
CX_EFFORT=file-effort
CX_TIER=file-tier
CX_SANDBOX=yolo
CONFIG
new_run
run task
args_are -m '<model>' -c model_reasoning_effort=file-effort -c service_tier=file-tier --dangerously-bypass-approvals-and-sandbox
pass 'default file is discovered by its documented path'

new_run
(CX_MODEL=example-model CX_EFFORT=env-effort CX_TIER=env-tier CX_SANDBOX=ro run task)
args_are -m example-model -c model_reasoning_effort=env-effort -c service_tier=env-tier -s read-only
pass 'environment overrides file defaults'

new_run
(CX_MODEL='<model>' run --model example-model --effort cli-effort --tier cli-tier --sandbox ro task)
args_are -m example-model -c model_reasoning_effort=cli-effort -c service_tier=cli-tier -s read-only
pass 'wrapper CLI options override environment and file defaults'

new_run
(CX_MODEL='<model>' CX_SANDBOX=yolo run task -- -m example-model -c model_reasoning_effort=native-effort -c service_tier=native-tier -s read-only)
args_are -m example-model -c model_reasoning_effort=native-effort -c service_tier=native-tier -s read-only
cat > "$expected" <<'WARNINGS'
cxe: native -m present; ignoring CX_MODEL from environment
cxe: native -c model_reasoning_effort present; ignoring CX_EFFORT from defaults file
cxe: native -c service_tier present; ignoring CX_TIER from defaults file
cxe: native -s present; ignoring CX_SANDBOX from environment
WARNINGS
sed -n '/^cxe: native /p' "$stderr" | cmp "$expected" - || fail 'expected one native override notice per setting'
pass 'native options override environment and file defaults with one notice per setting'

conflict_is() {
    cli_label=$1
    native_label=$2
    shift 2
    new_run
    before=$(wc -l < "$fake/calls")
    status_is 64 run "$@"
    printf 'cxe: conflict: %s (command line) vs %s (native after --)\n' "$cli_label" "$native_label" > "$expected"
    cmp "$expected" "$stderr" || fail 'conflict did not name both sources'
    test ! -s "$stdout" && test ! -e "$out" && test "$(wc -l < "$fake/calls")" = "$before" ||
        fail 'conflict printed argv, created artifacts, or started codex'
}
conflict_is --model -m --model '<model>' task -- -mexample-model
conflict_is --effort '-c model_reasoning_effort' --effort local task -- '-cmodel_reasoning_effort="native"'
conflict_is --fast '-c service_tier' --fast task -- -c service_tier=native
conflict_is '--sandbox ro' --sandbox --sandbox ro task -- --sandbox=read-only
conflict_is '--sandbox ro' --dangerously-bypass-approvals-and-sandbox \
    --dry-run --sandbox ro t -- --dangerously-bypass-approvals-and-sandbox
conflict_is '--sandbox ro' --yolo --dry-run --sandbox ro t -- --yolo
pass 'same-category CLI and native settings fail before argv or artifacts, even on dry-run'

for native in --dangerously-bypass-approvals-and-sandbox --approve-for-me --full-auto --yolo; do
    new_run
    run task -- "$native"
    args_are -m '<model>' -c model_reasoning_effort=file-effort -c service_tier=file-tier "$native"
    printf 'cxe: native %s present; ignoring CX_SANDBOX from defaults file\n' "$native" > "$expected"
    sed -n '/^cxe: native /p' "$stderr" | cmp "$expected" - || fail "wrong override notice for $native"
done
new_run
run --sandbox ro task -- --dangerously-bypass-hook-trust
args_are -m '<model>' -c model_reasoning_effort=file-effort -c service_tier=file-tier -s read-only --dangerously-bypass-hook-trust
pass 'sandbox aliases override sandbox defaults and hook trust stays independent'

new_run
run task -- --model=example-model --config=model_reasoning_effort=j -cservice_tier=j --sandbox=read-only
args_are --model=example-model --config=model_reasoning_effort=j -cservice_tier=j --sandbox=read-only
new_run
run task -- -mexample-model -cmodel_reasoning_effort=j -c=service_tier=j -sread-only
args_are -mexample-model -cmodel_reasoning_effort=j -c=service_tier=j -sread-only
pass 'attached short and long native options keep their argument boundaries'

new_run
run task -- -c 'model="example-model"' --config='approval_policy="never"'
args_are -c model_reasoning_effort=file-effort -c service_tier=file-tier -c 'model="example-model"' --config='approval_policy="never"'
printf '%s\n' CX_SANDBOX=yolo > "$HOME/.config/cx/defaults.env"
new_run
run task -- -c 'sandbox_mode="read-only"'
args_are -c 'sandbox_mode="read-only"'
grep -Fxq 'cxe: native -c sandbox_mode present; ignoring CX_SANDBOX from defaults file' "$stderr" ||
    fail 'native sandbox_mode did not explain suppressing default yolo'
pass 'TOML model, approval policy and sandbox mode are categorized before applying defaults'

new_run
(CX_SANDBOX= run task)
args_are
pass 'empty CX_SANDBOX masks the file default'

new_run
(CX_SANDBOX=yolo run --dry-run task -- --yolo)
printf '%s\n' codex exec --json -o "$out/last.txt" --yolo - > "$expected"
cmp "$expected" "$stdout" || fail 'native --yolo duplicated the environment sandbox setting'
printf '%s\n' 'cxe: native --yolo present; ignoring CX_SANDBOX from environment' > "$expected"
cmp "$expected" "$stderr" || fail 'expected one environment override notice for --yolo'
pass 'native --yolo suppresses an environment sandbox setting once'

new_run
run -m example-model --sandbox ro task -- --add-dir -mx -C -syolo -i -mn -p -sn -o fake-output \
    --output-schema -mn --color -sn --enable -mn --disable -sn --local-provider -mn \
    --remote -sn --remote-auth-token-env -mn --thread-source -sn --cyber-access-program -mn
args_are -m example-model -s read-only --add-dir -mx -C -syolo -i -mn -p -sn -o fake-output \
    --output-schema -mn --color -sn --enable -mn --disable -sn --local-provider -mn \
    --remote -sn --remote-auth-token-env -mn --thread-source -sn --cyber-access-program -mn
pass 'known native options consume their values before category scanning'

unlink "$HOME/.config/cx/defaults.env"
cfg="$HOME/custom defaults"
cat > "$cfg" <<'CONFIG'
CX_MODEL=$(touch SENTINEL)
CX_TIER=`touch ALSO_SENTINEL`
CX_SURPRISE=this-key-is-ignored
CONFIG
new_run
(CX_CONFIG="$cfg" run task)
args_are -m '$(touch SENTINEL)' -c 'service_tier=`touch ALSO_SENTINEL`'
test ! -e SENTINEL && test ! -e ALSO_SENTINEL || fail 'evaluated a config value'
grep -Fq CX_SURPRISE "$stderr" || fail 'no warning for unknown config key'
pass 'custom config keeps command substitutions literal and warns on unknown keys'

prompt=$(cat <<'PROMPT'
Two words, 'single' and "double", $HOME, `uname`, a \ slash.
第二行

@
PROMPT
)
prompt=${prompt%@}
printf %s "$prompt" > "$HOME/expected.prompt"
new_run
run "$prompt" -- -c foo=bar --add-dir '/a b'
args_are -c foo=bar --add-dir '/a b'
cmp "$HOME/expected.prompt" "$fake/stdin" && cmp "$fake/stdin" "$out/task.md" || fail 'positional prompt changed'
new_run
run 'two words' 'one more'
printf %s 'two words one more' > "$expected"
cmp "$expected" "$fake/stdin" || fail 'multiple positional words joined incorrectly'
pass 'native argv boundaries and positional prompt bytes survive verbatim'

new_run
/usr/bin/perl -e '
    my ($cxe, $out) = @ARGV;
    exec $cxe, "--out-dir", $out, "task:\xff\n", "--", "--add-dir", "dir:\x80" or die $!;
' "$cxe" "$out" >"$stdout" 2>"$stderr"
args_are --add-dir "$(printf 'dir:\200')"
printf 'task:\377\n' > "$expected"
cmp "$expected" "$fake/stdin" && cmp "$expected" "$out/task.md" || fail 'non-UTF-8 prompt bytes changed'
pass 'non-UTF-8 native argv and positional prompt bytes survive verbatim'

mkdir 'nested dir'
# NUL and trailing newlines are representable on stdin and in a task file.
printf 'a\000b\r\n\n\n' > 'task input'
new_run
run -C 'nested dir' --task-file 'task input'
args_are -C "$HOME/work/nested dir"
printf %s "$HOME/work/nested dir" > "$expected"
cmp "$expected" "$fake/cwd" || fail 'wrong child cwd'
cmp 'task input' "$fake/stdin" && cmp 'task input' "$out/task.md" || fail 'task file bytes changed'
new_run
run < 'task input'
cmp 'task input' "$fake/stdin" && cmp 'task input' "$out/task.md" || fail 'stdin bytes changed'
pass 'stdin and file inputs preserve bytes, and -C sets the child cwd'

before=$(wc -l < "$fake/calls")
new_run
status_is 64 run ''
grep -Fq 'cxe: empty prompt' "$stderr" || fail 'missing empty positional prompt diagnostic'
new_run
status_is 64 run </dev/null
grep -Fq 'cxe: empty prompt' "$stderr" || fail 'missing empty stdin diagnostic'
new_run
: > 'empty task'
status_is 64 run --task-file 'empty task'
grep -Fq 'cxe: empty prompt' "$stderr" || fail 'missing empty task file diagnostic'
new_run
status_is 64 run --task-file 'missing task'
grep -Fq 'open task file missing task' "$stderr" && test ! -e "$out" || fail 'missing task file created artifacts'
test "$(wc -l < "$fake/calls")" = "$before" || fail 'invalid input started codex'
pass 'empty prompts and a missing task file fail with 64 without starting codex'

before=$(wc -l < "$fake/calls")
printf '   \n\t\r' > 'blank task'
new_run
status_is 64 run "$(cat 'blank task')"
grep -Fq 'cxe: empty prompt' "$stderr" || fail 'missing whitespace-only prompt diagnostic'
test "$(cat "$out/exit.code")" = 64 && cmp 'blank task' "$out/task.md" ||
    fail 'whitespace-only prompt did not leave the usual empty-prompt artifacts'
new_run
printf '\r\n\t ' > 'blank task'
status_is 64 run --task-file 'blank task'
new_run
status_is 64 run < 'blank task'
test "$(wc -l < "$fake/calls")" = "$before" || fail 'whitespace-only prompts started codex'
pass 'ASCII whitespace-only prompts are empty for all three input sources'

for controls in '\013' '\014' '\013\014'; do
    new_run
    printf '%b' "$controls" > "$expected"
    run < "$expected" || fail 'a VT/FF-only prompt was rejected'
    cmp "$expected" "$fake/stdin" && cmp "$expected" "$out/task.md" || fail 'VT/FF prompt bytes changed'
done
pass 'VT and FF count as content and pass through byte for byte'

new_run
run ' a '
printf %s ' a ' > "$expected"
cmp "$expected" "$fake/stdin" && cmp "$expected" "$out/task.md" || fail 'surrounding whitespace changed'
new_run
/usr/bin/perl -e 'print " " x 8192, "\x0b", " \r\n"' > "$expected"
run < "$expected"
cmp "$expected" "$fake/stdin" && cmp "$expected" "$out/task.md" || fail 'nonempty prompt after a whitespace prefix changed'
pass 'nonempty prompts keep their surrounding whitespace byte for byte'

new_run
mkdir "$out"
chmod 1700 "$out"
(FAKE_EXIT=23 status_is 23 run task)
printf '23\n' > "$expected"
cmp "$expected" "$out/exit.code" || fail 'wrong exit.code'
printf 'fake answer\n' > "$expected"
cmp "$expected" "$out/last.txt" || fail 'wrong last.txt'
printf '{"type":"fake"}\n' > "$expected"
cmp "$expected" "$out/events.jsonl" || fail 'wrong events.jsonl'
printf 'fake diagnostic\n' > "$expected"
cmp "$expected" "$out/stderr.log" || fail 'wrong stderr.log'
grep -Fq "$out" "$stderr" && grep -Fq "$out/last.txt" "$stderr" && grep -Fq 23 "$stderr" || fail 'run summary missing'
if grep -Fq 'fake answer' "$stdout" "$stderr"; then fail 'non-TTY leaked last message'; fi
# Ask lstat for mode bits without depending on BSD or GNU stat syntax.
/usr/bin/perl -e '
    my $dir = shift;
    for my $name ("", qw(task.md cmd.txt events.jsonl last.txt stderr.log exit.code)) {
        my $path = $name ? "$dir/$name" : $dir;
        my $mode = (lstat $path)[2];
        die "wrong permissions: $path" unless defined($mode) && ($mode & 07777) == ($name ? 0600 : 0700);
    }
' "$out"
pass 'all six private artifacts, exit status 23 and non-TTY summary'

failure_tail_is() {
    tail_label=$1
    shift
    printf 'cxe: exit 3; last: %s/last.txt\ncxe: stderr tail:%s\n' "$out" "$tail_label" > "$expected"
    printf '%s\n' "$@" >> "$expected"
    sed -n '/^cxe: exit /,$p' "$stderr" | cmp "$expected" - || fail 'unexpected failure stderr tail'
}

new_run
diagnostic=$(printf 'first\nsecond\nlast')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
failure_tail_is '' first second last
printf %s "$diagnostic" > "$expected"
cmp "$expected" "$out/stderr.log" || fail 'displayed tail modified stderr.log'
test ! -s "$stdout" || fail 'failure stderr tail leaked to stdout'
pass 'a failed run reports Codex stderr after its exit summary'

new_run
diagnostic=$(/usr/bin/perl -e 'print "line $_\n" for 1..12')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
failure_tail_is ' (truncated)' 'line 3' 'line 4' 'line 5' 'line 6' 'line 7' 'line 8' 'line 9' 'line 10' 'line 11' 'line 12'
new_run
diagnostic=$(/usr/bin/perl -e 'print "discard this prefix\n", "x" x 4096, "end"')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
failure_tail_is ' (truncated)' "$(/usr/bin/perl -e 'print "x" x 2044, "end"')"
pass 'failure stderr is capped at the last 10 lines and 2048 bytes and marked as truncated'

new_run
diagnostic=$(printf 'color\033[31m\r\377\302\233\342\200\256\t中文\nlast')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
failure_tail_is '' "$(printf 'color?[31m????\t中文')" last
if grep -Fq "$(printf '\033')" "$stderr"; then fail 'failure stderr emitted an escape byte'; fi
printf %s "$diagnostic" > "$expected"
cmp "$expected" "$out/stderr.log" || fail 'sanitization modified stderr.log'
pass 'failure stderr replaces controls and invalid UTF-8 and preserves printable text'

new_run
(FAKE_STDERR='successful diagnostic' run task)
printf 'cxe: out-dir: %s\ncxe: exit 0; last: %s/last.txt\n' "$out" "$out" > "$expected"
cmp "$expected" "$stderr" || fail 'successful run printed a stderr tail'
new_run
(FAKE_EXIT=3 FAKE_STDERR= status_is 3 run task)
printf 'cxe: out-dir: %s\ncxe: exit 3; last: %s/last.txt\ncxe: see %s/events.jsonl for details\n' \
    "$out" "$out" "$out" > "$expected"
cmp "$expected" "$stderr" || fail 'empty failure stderr should point only to events.jsonl after the summary'
pass 'successful runs suppress the tail and empty failure logs point to events.jsonl'

new_run
(umask 022; FAKE_REPLACE_LAST=1 run task)
test "$(cat "$fake/umask")" = 022 || fail 'codex did not inherit the caller umask'
test "$(cat "$out/last.txt")" = 'replacement answer' || fail 'last message was not replaced'
/usr/bin/perl -e 'exit ((((lstat $ARGV[0])[2] & 07777) == 0600) ? 0 : 1)' "$out/last.txt" ||
    fail 'replacement last.txt has incorrect permissions'
pass 'an atomically replaced last.txt ends with mode 0600 while codex inherits umask 022'

new_run
before=$(wc -l < "$fake/calls")
run --dry-run --fast 'secret prompt' -- --add-dir 'a b'
printf '%s\n' codex exec --json -o "$out/last.txt" -c service_tier=fast --add-dir 'a b' - > "$expected"
cmp "$expected" "$stdout" || fail 'dry-run argv mismatch'
test "$(wc -l < "$fake/calls")" = "$before" && test ! -e "$out" || fail 'dry-run had side effects'
pass 'dry-run prints only argv and neither invokes codex nor creates artifacts'

new_run
status_is 64 run --unknown
grep -Fq -- '--unknown' "$stderr" || fail 'usage error lacks option-specific diagnostic'
status_is 64 run --sandbox unmatched 'task'
status_is 64 run --model
status_is 64 run --task-file 'task input' 'extra task'
mv "$HOME/bin/codex" "$HOME/bin/hidden-codex"
status_is 127 run 'task'
grep -Eiq 'exec codex|codex executable not found' "$stderr" || fail 'missing codex lacks diagnostic'
mv "$HOME/bin/hidden-codex" "$HOME/bin/codex"
pass 'invalid usage and missing CLI have distinct exit codes'

CX_OUT_ROOT="$HOME/alternate root" "$cxe" root-test >"$stdout" 2>"$stderr"
set -- "$HOME/alternate root"/*/task.md
test "$#" -eq 1 && test -f "$1" || fail 'CX_OUT_ROOT ignored'
"$cxe" default-root-test >"$stdout" 2>"$stderr"
set -- "$HOME/.cache/cx/runs"/*/task.md
test "$#" -eq 1 && test -f "$1" || fail 'default output root ignored'
printf '%s\n' "$1" | grep -Eq '/[0-9]{8}-[0-9]{6}-[0-9]+/task\.md$' || fail 'unexpected default run basename'
defaults_file=$HOME/.config/cx/defaults.env
printf 'CX_OUT_ROOT=%s\nCX_TIER=file-tier\n' "$HOME/file root" > "$defaults_file"
"$cxe" file-root-test >"$stdout" 2>"$stderr"
set -- "$HOME/file root"/*/task.md
test "$#" -eq 1 && test -f "$1" || fail 'CX_OUT_ROOT from the defaults file ignored'
pass 'default, environment-selected and file-selected output roots'

new_run
(CX_TIER= run task)
args_are
unlink "$defaults_file"
pass 'empty CX_TIER masks the file tier without appending service_tier'

new_run
mkdir "$out"
chmod 0755 "$out"
printf 'keep this\n' > "$out/notes"
before=$(wc -l < "$fake/calls")
status_is 64 run task
printf 'cxe: out-dir %s is not empty and has mode 0755; use a new path or an empty directory, or chmod 700 it\n' \
    "$out" > "$expected"
cmp "$expected" "$stderr" || fail 'nonempty out-dir diagnostic should name the path, octal mode and remedies'
test ! -e "$out/task.md" && test "$(wc -l < "$fake/calls")" = "$before" &&
    test "$(cat "$out/notes")" = 'keep this' || fail 'nonempty open out-dir was modified or started Codex'
chmod 0700 "$out"
run task
test "$(cat "$out/notes")" = 'keep this' && test -f "$out/task.md" || fail 'nonempty private out-dir behavior changed'
new_run
mkdir "$out"
chmod 0755 "$out"
run task
/usr/bin/perl -e 'exit (((lstat $ARGV[0])[2] & 07777) != 0700)' "$out" || fail 'empty out-dir was not tightened to 0700'
pass 'nonempty open out-dir is refused, nonempty private out-dir is accepted and empty out-dir becomes private'

new_run
mkdir "$out"
printf 'keep this' > "$HOME/untouched"
ln -s "$HOME/untouched" "$out/task.md"
before=$(wc -l < "$fake/calls")
code=0
run injected || code=$?
test "$code" -ge 64 && test "$(wc -l < "$fake/calls")" = "$before" || fail 'artifact collision accepted'
test "$(cat "$HOME/untouched")" = 'keep this' || fail 'followed an existing artifact symlink'
pass 'existing artifact links cannot redirect prompt writes'

signal_test() {
    for pid_file in ready signal pid gc.pid release terms; do
        test ! -e "$fake/$pid_file" || unlink "$fake/$pid_file"
    done
    /usr/bin/perl "$(dirname "$0")/signal.pl" "$1" "$2" "$cxe" "$out" "$3"
}

for sig in TERM INT HUP QUIT; do
    wait_mode=child
    case "$sig" in
        TERM) code=143 ;;
        INT) code=130 ;;
        HUP) code=129; wait_mode=grandchild ;;
        QUIT) code=131 ;;
    esac
    new_run
    (FAKE_WAIT=$wait_mode signal_test child "$sig" "$code") || fail "signal $sig"
    test "$(cat "$fake/signal")" = "$sig" || fail "fake codex did not receive $sig"
    test "$(cat "$out/exit.code")" = "$code" || fail "exit.code after $sig"
    grep -Fxq 'cxe: stderr tail:' "$stderr" && grep -Fxq 'fake diagnostic' "$stderr" ||
        fail "missing stderr tail after $sig"
    if test "$sig" = HUP; then
        pass 'SIGHUP terminates codex and its grandchild with exit.code 129'
    else
        pass "SIG$sig reaches and terminates codex, preserving status $code"
    fi

    new_run
    before=$(wc -l < "$fake/calls")
    signal_test stdin "$sig" "$code" || fail "signal $sig while awaiting input"
    test "$(cat "$out/exit.code")" = "$code" || fail "exit.code after $sig while awaiting input"
    test "$(wc -l < "$fake/calls")" = "$before" || fail 'codex started on interrupted stdin'
    pass "SIG$sig during stdin capture records $code without starting codex"
done
new_run
(FAKE_WAIT=stubborn signal_test child TERM 137) || fail 'stubborn process group'
test "$(cat "$out/exit.code")" = 137 || fail 'exit.code after escalating to KILL'
grep -Fxq 'cxe: stderr tail:' "$stderr" && grep -Fxq 'fake diagnostic' "$stderr" || fail 'missing stderr tail after KILL'
pass 'a stubborn codex and grandchild are killed together after two seconds with exit.code 137'

new_run
(FAKE_WAIT=stubborn-grandchild signal_test child TERM 137) || fail 'stubborn codex and signal-ignoring grandchild'
pass 'escalation kills a codex and grandchild that both ignore TERM'

new_run
(FAKE_WAIT=exit-cleanly signal_test child TERM 143) || fail 'clean child exit after TERM'
test "$(cat "$fake/signal")" = TERM || fail 'cleanly exiting codex did not receive TERM'
pass 'a clean codex exit after TERM records 143 and kills the signal-ignoring grandchild'

for sig in HUP INT QUIT; do
    case $sig in
        HUP) code=129 ;;
        INT) code=130 ;;
        QUIT) code=131 ;;
    esac
    new_run
    (FAKE_WAIT=exit-cleanly signal_test child "$sig" "$code") || fail "clean child exit after $sig"
    test "$(cat "$fake/signal")" = "$sig" || fail "cleanly exiting codex did not receive $sig"
    pass "a clean codex exit after $sig records $code and kills the signal-ignoring grandchild"
done

new_run
(FAKE_WAIT=count-term signal_test repeat TERM 137) || fail 'repeated TERM cancellation'
pass 'three spaced TERMs reach codex once, then escalation records 137'

new_run
(FAKE_WAIT=child signal_test burst TERM 143) || fail 'TERM burst during artifact finalization'
pass 'exit.code stays complete across 100 repeated TERM runs'

new_run
(FAKE_WAIT=release FAKE_EXIT=23 signal_test nohup HUP 23) || fail 'inherited HUP ignore'
pass 'nohup-style HUP ignore survives in wrapper and codex, preserving normal exit 23'

new_run
(FAKE_WAIT=grandchild signal_test nohup TERM 143) || fail 'TERM after inherited HUP ignore'
test "$(cat "$fake/signal")" = TERM || fail 'nohup-style codex did not receive TERM'
pass 'wrapper takes over even an inherited TERM ignore and cleans the process group'

for sig in HUP INT QUIT; do
    new_run
    (FAKE_WAIT=release signal_test "ignore-$sig" "$sig" 0) || fail "inherited $sig ignore"
    new_run
    (FAKE_WAIT=grandchild signal_test "ignore-$sig" TERM 143) || fail "TERM after inherited $sig ignore"
    test "$(cat "$fake/signal")" = TERM || fail "codex did not receive TERM with inherited $sig ignore"
    pass "inherited $sig ignore lets the wrapper and codex exit normally, while TERM still cleans the group"
done

new_run
signal_test late TERM 0 || fail 'late TERM after artifact finalization'
pass 'TERM after finalization leaves the process status and exit.code at zero'

echo "# $count command-level checks passed"
