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

new_run
run 'minimal task'
args_are
pass 'no wrapper settings are injected by default'

new_run
run -m hypothetical -e unlisted --tier future --sandbox yolo task
args_are -m hypothetical -c model_reasoning_effort=unlisted -c service_tier=future --dangerously-bypass-approvals-and-sandbox
pass 'explicit model, effort, tier and yolo reach the fake CLI in full'

new_run
run --tier default task
args_are -c service_tier=default
new_run
run --fast --sandbox ws task
args_are -c service_tier=fast -s workspace-write
pass 'default tier, fast shorthand and workspace sandbox mapping'

mkdir -p "$HOME/.config/cxe"
cat > "$HOME/.config/cx/defaults.env" <<'CONFIG'
# personal defaults

CX_MODEL=file-model
CX_EFFORT=file-effort
CX_TIER=file-tier
CX_SANDBOX=ws
CONFIG
new_run
run task
args_are -m file-model -c model_reasoning_effort=file-effort -c service_tier=file-tier -s workspace-write
pass 'default file is discovered by its documented path'

new_run
(CX_MODEL=env-model CX_EFFORT=env-effort CX_TIER=env-tier CX_SANDBOX=ro run task)
args_are -m env-model -c model_reasoning_effort=env-effort -c service_tier=env-tier -s read-only
pass 'environment overrides file defaults'

new_run
(CX_MODEL=env-model run --model cli-model --effort cli-effort --tier cli-tier --sandbox ro task)
args_are -m cli-model -c model_reasoning_effort=cli-effort -c service_tier=cli-tier -s read-only
pass 'wrapper CLI options override environment and file defaults'

new_run
(CX_MODEL=env-model CX_SANDBOX=yolo run task -- -m native -c model_reasoning_effort=native-effort -c service_tier=native-tier -s read-only)
args_are -m native -c model_reasoning_effort=native-effort -c service_tier=native-tier -s read-only
pass 'native options override environment and file defaults'

for native in --dangerously-bypass-approvals-and-sandbox --approve-for-me --full-auto; do
    new_run
    run --model local --effort local --fast --sandbox ws task -- --model native -c model_reasoning_effort=n -c service_tier=n "$native"
    args_are --model native -c model_reasoning_effort=n -c service_tier=n "$native"
done
new_run
run --sandbox yolo task -- --sandbox read-only
args_are -m file-model -c model_reasoning_effort=file-effort -c service_tier=file-tier --sandbox read-only
pass 'same-category native options suppress wrapper options, including sandbox aliases'

new_run
run --model cli --effort cli --tier cli --sandbox yolo task -- --model=joined --config=model_reasoning_effort=j -cservice_tier=j --sandbox=read-only
args_are --model=joined --config=model_reasoning_effort=j -cservice_tier=j --sandbox=read-only
pass 'attached native model, config and sandbox values keep their argument boundaries'

rm "$HOME/.config/cx/defaults.env"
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
pass 'default and environment-selected output roots'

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

for sig in TERM INT; do
    case "$sig" in TERM) code=143 ;; INT) code=130 ;; esac
    new_run
    rm -f "$fake/signal" "$fake/pid"
    FAKE_WAIT=1 /usr/bin/perl "$(dirname "$0")/signal.pl" child "$sig" "$cxe" "$out" || fail "signal $sig"
    test "$(cat "$fake/signal")" = "$sig" || fail "fake codex did not receive $sig"
    test "$(cat "$out/exit.code")" = "$code" || fail "exit.code after $sig"
    pass "SIG$sig reaches and terminates codex, preserving status $code"

    new_run
    before=$(wc -l < "$fake/calls")
    /usr/bin/perl "$(dirname "$0")/signal.pl" stdin "$sig" "$cxe" "$out" || fail "signal $sig while awaiting input"
    test "$(cat "$out/exit.code")" = "$code" || fail "exit.code after $sig while awaiting input"
    test "$(wc -l < "$fake/calls")" = "$before" || fail 'codex started on interrupted stdin'
    pass "SIG$sig during stdin capture records $code without starting codex"
done
echo "# $count command-level checks passed"
