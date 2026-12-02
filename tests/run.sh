#!/bin/sh
set -eu
umask 077
tests=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
real_home=$HOME
test_home=$(mktemp -d /tmp/cx-tests-XXXXXXXX)
test_home=$(cd -P "$test_home" && pwd)
trap 'rm -rf "$test_home"' EXIT
trap 'exit 1' HUP INT TERM
export TMPDIR="$test_home/tmp"
mkdir -p "$TMPDIR" "$test_home/bin" "$test_home/work"
cp "$tests/fake-codex" "$test_home/bin/codex"
chmod +x "$test_home/bin/codex"
# A wrapper may use fnm's Node. Keep all directories containing a real codex off PATH.
if node_path=$(command -v node); then ln -s "$node_path" "$test_home/bin/node"; fi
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
set -- /bin/sh "$tests/suite.sh" "$tests/../bin/cx"
if test "$(uname -s)" = Darwin; then
    # External Codex/Claude sessions may change their own state during these tests.
    # Restrict every test and descendant even if another process is writing concurrently.
    set -- /usr/bin/sandbox-exec -D "TEST_HOME=$test_home" -p '
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath (param "TEST_HOME")) (literal "/dev/null"))
    ' "$@"
    guarded=yes
else
    guarded=no
fi
result=0
/usr/bin/env -i HOME="$test_home" TMPDIR="$TMPDIR" PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C "$@" || result=$?
snapshot > "$test_home/after"
if ! cmp -s "$test_home/before" "$test_home/after"; then
    changed=$(awk 'NR==FNR { first[$1]=$2; next } first[$1]!=$2 { print $1 }' "$test_home/before" "$test_home/after" | xargs)
    if test "$guarded" = yes; then
        echo "# Concurrent writes in $changed (test processes were write-confined to temporary HOME)." >&2
    else
        echo "Protected directory metadata changed during tests: $changed" >&2
        result=1
    fi
fi
if test "$result" -eq 0; then echo 'ok - protected HOME directory snapshots checked'; fi
exit "$result"
