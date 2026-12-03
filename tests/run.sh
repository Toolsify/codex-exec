#!/bin/sh
set -eu
umask 077
tests=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
repo=${tests%/*}
real_home=$HOME
test_home=$(mktemp -d /tmp/cx-tests-XXXXXXXX)
test_home=$(cd -P "$test_home" && pwd)
canary=
cleanup() {
    find "$test_home" -delete
    if test -n "$canary"; then find "$canary" -delete; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
export TMPDIR="$test_home/tmp"
mkdir -p "$TMPDIR" "$test_home/bin" "$test_home/work"
cp "$tests/fake-codex" "$test_home/bin/codex"
chmod +x "$test_home/bin/codex"
# Only the fake CLI and stock system utilities are available to the test processes.
if PATH=/usr/bin:/bin command -v codex >/dev/null; then
    echo 'The system PATH contains a real codex and cannot isolate the missing-CLI test.' >&2
    exit 1
fi

# Only lstat metadata goes into these hashes. No file contents or symlink targets are read.
snapshot() {
    /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/perl -MFile::Find -MDigest::SHA -MTime::HiRes -e '
        for my $dir (qw(.codex .claude .config .local)) {
            my $hash = Digest::SHA->new(256);
            my $path = "$ARGV[0]/$dir";
            if (-d $path) {
                find({no_chdir => 1, preprocess => sub { sort @_ }, wanted => sub {
                    my @s = Time::HiRes::lstat($_);
                    # Exclude atime, which reading a directory can update.
                    $hash->add(join("\0", $_, @s[0..7,9,10]), "\0") if @s;
                }}, $path);
            }
            print "$dir ", $hash->hexdigest, "\n";
        }
    ' "$real_home"
}
cd "$test_home/work"
snapshot > "$test_home/before"
sandbox_profile=
if test "$(uname -s)" = Darwin; then
    canary=$(mktemp -d /tmp/cx-canary-XXXXXX)
    # External Codex/Claude sessions may change their own state during these tests.
    # Restrict every test and descendant even if another process is writing concurrently.
    sandbox_profile="$test_home/sandbox.sb"
    cat >"$sandbox_profile" <<'PROFILE'
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath (param "TEST_HOME")) (literal "/dev/null"))
PROFILE
    set -- /usr/bin/sandbox-exec -D "TEST_HOME=$test_home" -f "$sandbox_profile"
    guarded=yes
else
    set --
    guarded=no
fi
result=0
/usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C \
    "$@" /bin/sh -s "$tests" "$canary" <<'TESTS' || result=$?
set -eu
tests=$1
canary=$2
if test -n "$canary"; then
    if /usr/bin/touch "$canary/probe" 2>"$HOME/canary.err" || test -e "$canary/probe"; then
        echo 'Sandbox canary wrote outside the temporary HOME.' >&2
        exit 1
    fi
    if ! grep -Eq 'Operation not permitted|Permission denied' "$HOME/canary.err"; then
        cat "$HOME/canary.err" >&2
        echo 'Sandbox canary did not report a permission error.' >&2
        exit 1
    fi
    echo 'ok - sandbox canary denied a write outside the temporary HOME'
fi

repo=${tests%/*}
/usr/bin/perl "$tests/plugin.pl" "$repo"
install_home="$HOME/install-home"
mkdir "$install_home"
test_install() {
    install_home=$(cd -P "$install_home" && pwd -P)
    case "$install_home" in
        /tmp/cx-*/install-home|/private/tmp/cx-*/install-home) ;;
        *) echo "Unsafe installer test HOME: $install_home" >&2; exit 1 ;;
    esac
    HOME="$install_home" /bin/sh "$repo/install.sh" "$@"
}
test_install --dry-run >"$HOME/install.plan"
printf '%s -> %s\n' "$install_home/.local/bin/cxe" "$repo/bin/cxe" >"$HOME/install.expected"
cmp "$HOME/install.expected" "$HOME/install.plan"
if test -n "$(ls -A "$install_home")"; then
    echo 'Installer dry-run wrote to the temporary HOME.' >&2
    exit 1
fi
echo 'ok - installer dry-run lists only the terminal link and creates nothing'

test_install >"$HOME/install.plan"
installed="$install_home/.local/bin/cxe"
if ! test -L "$installed" || test "$(readlink "$installed")" != "$repo/bin/cxe"; then
    echo 'Installer did not create the expected cxe symlink.' >&2
    exit 1
fi
echo 'ok - installer creates only the cxe symlink in the temporary HOME'

test_install >"$HOME/install.plan"
if ! test -L "$installed" || test "$(readlink "$installed")" != "$repo/bin/cxe"; then
    echo 'Installer did not preserve the existing cxe symlink.' >&2
    exit 1
fi
echo 'ok - installer is idempotent for its own cxe symlink'

unlink "$installed"
printf 'foreign cxe\n' >"$install_home/.local/bin/cxe"
install_status=0
test_install --dry-run 2>"$HOME/install.err" || install_status=$?
if test "$install_status" -ne 73 || test "$(cat "$install_home/.local/bin/cxe")" != 'foreign cxe'; then
    cat "$HOME/install.err" >&2
    echo 'Installer dry-run did not refuse the existing foreign file.' >&2
    exit 1
fi
echo 'ok - installer dry-run refuses an existing foreign file with exit 73'

install_status=0
test_install 2>"$HOME/install.err" || install_status=$?
if test "$install_status" -ne 73 || test -L "$installed" || test "$(cat "$installed")" != 'foreign cxe'; then
    cat "$HOME/install.err" >&2
    echo 'Installer did not refuse the existing foreign file.' >&2
    exit 1
fi
echo 'ok - installer refuses an existing foreign file with exit 73'

/bin/sh "$tests/suite.sh" "$tests/../bin/cxe" </dev/null

if command -v zsh >/dev/null; then
    calls=$HOME/fake/calls
    before=$(wc -l < "$calls")
    PATH="$tests/../bin:$PATH" CX_OUT_ROOT="$HOME/alias-dry" \
        zsh -fc 'alias cx=codex; eval "cxe --dry-run t"' >"$HOME/alias.argv"
    if ! grep -Fxq codex "$HOME/alias.argv" || ! grep -Fxq exec "$HOME/alias.argv" ||
       test "$(wc -l < "$calls")" != "$before" || test -e "$HOME/alias-dry"; then
        echo 'cxe dry-run under zsh did not stay in the wrapper.' >&2
        exit 1
    fi
    PATH="$tests/../bin:$PATH" \
        zsh -fc 'alias cx=codex; eval "cxe --out-dir \"\$1\" t"' zsh "$HOME/alias-live"
    printf 'exec\0' >"$HOME/alias.expected"
    if ! dd if="$HOME/fake/argv" bs=5 count=1 2>/dev/null | cmp -s "$HOME/alias.expected" - ||
       test "$(wc -l < "$calls")" -ne "$((before + 1))"; then
        echo 'cxe under zsh did not start the fake CLI exactly once with exec.' >&2
        exit 1
    fi
    echo 'ok - zsh alias cx=codex leaves cxe dry-run and fake exec intact'

    # eval parses the command after the alias is defined, including this control.
    printf 'alias-probe\0' >"$HOME/alias.expected"
    if ! PATH="$tests/../bin:$PATH" zsh -fc 'alias cx=codex; eval "cx alias-probe"' \
        >"$HOME/alias.control" 2>&1 ||
       ! cmp -s "$HOME/alias.expected" "$HOME/fake/argv" ||
       test "$(wc -l < "$calls")" -ne "$((before + 2))"; then
        cat "$HOME/alias.control" >&2
        echo 'zsh alias control did not send cx directly to the fake codex.' >&2
        exit 1
    fi
    echo 'ok - zsh alias control sends cx directly to fake codex'
else
    echo 'ok - zsh alias check # SKIP zsh is unavailable'
fi
TESTS

if test "$result" -eq 0; then
    # Darwin refuses to exec setuid ps inside Seatbelt. Keep the PID inspectors
    # outside, and enter the same sandbox for each wrapper they launch.
    /usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C \
        /usr/bin/perl "$tests/guardian.pl" "$repo/bin/cxe" "$@" || result=$?
fi

test_storm() {
    /usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C \
        CXE_STORM_SANDBOX_PROFILE="$sandbox_profile" CXE_STORM_SANDBOX_HOME="$test_home" \
        /usr/bin/perl "$tests/storm.pl" "$repo/bin/cxe" "$@"
}
if test "$result" -eq 0; then
    test_storm "${CXE_STORM_ROUNDS-4}" kill9 || result=$?
fi
if test "$result" -eq 0; then
    test_storm 2 kill9-started || result=$?
fi
if test "$result" -eq 0; then
    test_storm "${CXE_STORM_ROUNDS-24}" || result=$?
fi

if test "$result" -eq 0; then
    if PATH=/usr/bin:/bin command -v script >/dev/null; then
        tty_out=$test_home/tty
        tty_log=$test_home/tty.log
        if test "$guarded" = yes; then
            # Allocate the device before entering Seatbelt. The wrapper and fake CLI stay confined.
            /usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C \
                /usr/bin/script -q /dev/null "$@" "$tests/../bin/cxe" --out-dir "$tty_out" task \
                </dev/null >"$tty_log" 2>&1 || result=$?
        else
            /usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C \
                CXE_TEST_BIN="$tests/../bin/cxe" CXE_TEST_OUT="$tty_out" \
                script -q -e -c 'exec "$CXE_TEST_BIN" --out-dir "$CXE_TEST_OUT" task' /dev/null \
                </dev/null >"$tty_log" 2>&1 || result=$?
        fi
        if test "$result" -eq 0 && grep -Fq 'fake answer' "$tty_log" &&
           test -f "$tty_out/exit.code" && test "$(cat "$tty_out/exit.code")" = 0; then
            echo 'ok - TTY displays the last message'
        else
            cat "$tty_log" >&2
            echo 'TTY did not display the last message of a successful run.' >&2
            result=1
        fi
    else
        echo 'ok - TTY check # SKIP script(1) is unavailable'
    fi
fi

snapshot > "$test_home/after"
changed=
if ! cmp -s "$test_home/before" "$test_home/after"; then
    changed=$(awk 'NR==FNR { first[$1]=$2; next } first[$1]!=$2 { print $1 }' "$test_home/before" "$test_home/after" | xargs)
    echo "# Protected HOME directory metadata changed during tests: $changed"
    if test "$guarded" = no; then
        result=1
    fi
fi
if test "$result" -eq 0; then
    if test -n "$changed"; then
        echo 'ok - sandbox confined test writes; snapshot differences listed above are host-side concurrent writes'
    else
        echo 'ok - protected HOME directory snapshots match'
    fi
fi
exit "$result"
