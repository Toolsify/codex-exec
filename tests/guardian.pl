#!/usr/bin/perl
use strict;
use warnings;
use File::Path qw(make_path remove_tree);
use File::Temp qw(tempdir);
use IO::Select;
use POSIX qw(SIGKILL WNOHANG WIFSIGNALED WTERMSIG setpgid _exit);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC usleep);

my ($cxe, @launcher) = @ARGV;
my $work = tempdir('guardian-XXXXXXXX', DIR => $ENV{HOME});
my ($run, $decoy);

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub await {
    my ($deadline, $check, $message) = @_;
    while (1) {
        return if $check->();
        die "$message\n" if now() >= $deadline;
        usleep(5_000);
    }
}

sub read_file {
    my ($path) = @_;
    open my $file, '<:raw', $path or return;
    return do { local $/; <$file> } // '';
}

sub write_file {
    my ($path, $value) = @_;
    open my $file, '>', $path or die "open $path: $!\n";
    print {$file} $value or die "write $path: $!\n";
    close $file or die "close $path: $!\n";
}

sub read_pid {
    my ($path) = @_;
    my $pid = read_file($path);
    return defined($pid) && $pid =~ /\A[0-9]+\z/ && $pid > 1 ? $pid : undef;
}

sub process_info {
    my (@pids) = grep { defined($_) && kill(0, $_) } @_;
    return () unless @pids;
    open my $ps, '-|', '/bin/ps', '-o', 'pid=,ppid=,pgid=,stat=', '-p', join(',', @pids)
        or die "inspect recorded PIDs: $!\n";
    my %info;
    while (<$ps>) {
        $info{$1} = { parent => $2, group => $3, state => $4 }
            if /\A\s*(\d+)\s+(\d+)\s+(\d+)\s+(\S+)/;
    }
    close $ps; # ps returns 1 if none of the requested PIDs still exist.
    return %info;
}

sub running {
    my %info = process_info(@_);
    return grep { $info{$_}{state} !~ /\AZ/ } keys %info;
}

sub reap_wrapper {
    return 1 if defined $run->{status};
    return 0 unless waitpid($run->{wrapper}, WNOHANG) == $run->{wrapper};
    $run->{status} = $?;
    return 1;
}

END {
    local $?;
    if ($run && ($run->{wrapper} // 0) > 1) {
        # Clean up only the current case's recorded wrapper and family.
        if (!reap_wrapper()) {
            kill 'KILL', $run->{wrapper};
            await(now() + 1, \&reap_wrapper, 'cleanup could not reap wrapper');
        }
        $run->{fake} //= read_pid("$run->{log}/pid");
        $run->{sleep} //= read_pid("$run->{log}/gc.pid");
        my @pids = @{$run}{qw(fake sleep guardian)};
        my @live = running(@pids);
        kill 'KILL', @live if @live;
        await(now() + 1, sub { !running(@pids) }, 'cleanup found surviving recorded processes');
    }
    if ($decoy) {
        if (waitpid($decoy, WNOHANG) == 0) {
            kill 'KILL', $decoy;
            await(now() + 1, sub { waitpid($decoy, WNOHANG) == $decoy }, 'cleanup could not reap decoy');
        }
    }
}

sub launch {
    my ($name, $mode, %extra_env) = @_;
    my $home = "$work/$name";
    $run = { log => "$home/fake", out => "$home/out" };
    make_path($run->{log});
    pipe my $stdout, my $out_writer or die "stdout pipe: $!\n";
    pipe my $stderr, my $err_writer or die "stderr pipe: $!\n";
    $SIG{$_} = 'DEFAULT' for qw(HUP INT QUIT TERM PIPE);
    $run->{wrapper} = fork() // die "fork wrapper: $!\n";
    if (!$run->{wrapper}) {
        @ENV{keys %extra_env} = values %extra_env;
        $ENV{HOME} = $home;
        $ENV{FAKE_WAIT} = $mode;
        close $stdout;
        close $stderr;
        open STDIN, '<', '/dev/null' or _exit(97);
        open STDOUT, '>&', $out_writer or _exit(97);
        open STDERR, '>&', $err_writer or _exit(97);
        close $out_writer;
        close $err_writer;
        exec @launcher, $cxe, '--out-dir', $run->{out}, 'guardian test' or _exit(98);
    }
    close $out_writer;
    close $err_writer;
    $run->{pipes} = IO::Select->new($stdout, $stderr);
}

sub check_group {
    my ($fake, $guardian, $sleep) = @_;
    # A private guardian group is identified by the live fake's PGID and
    # verified against parentage while the wrapper is still alive.
    my %info = process_info($fake, $guardian, $sleep);
    die "fake process $fake is missing\n" unless $info{$fake};
    my $group = $info{$fake}{group};
    die "fake process did not join the guardian group\n" unless $group == $guardian && $fake != $guardian;
    die "guardian is not the group leader and a child of the wrapper\n"
        unless $info{$guardian} && $info{$guardian}{group} == $guardian
            && $info{$guardian}{parent} == $run->{wrapper} && $info{$guardian}{state} !~ /\AZ/;
    die "fake process is not a child of the wrapper\n" unless $info{$fake}{parent} == $run->{wrapper};
    if (defined $sleep) {
        die "sleep did not inherit the guardian group\n"
            unless $info{$sleep} && $info{$sleep}{parent} == $fake && $info{$sleep}{group} == $guardian;
    }
    @{$run}{qw(fake guardian sleep)} = ($fake, $guardian, $sleep);
}

sub ready {
    my $log = $run->{log};
    await(now() + 5, sub { -s "$log/ready" }, 'fake codex did not become ready');
    my $fake = read_pid("$log/pid") or die "missing fake PID\n";
    my $sleep = read_pid("$log/gc.pid") or die "missing sleep PID\n";
    my %info = process_info($fake);
    my $guardian = $info{$fake}{group} or die "missing fake PGID\n";
    check_group($fake, $guardian, $sleep);
}

sub await_eof {
    my ($deadline) = @_;
    my $pipes = $run->{pipes};
    while ($pipes->count) {
        my $remaining = $deadline - now();
        die "wrapper stdout/stderr did not reach EOF within one second\n" if $remaining <= 0;
        for my $pipe ($pipes->can_read($remaining)) {
            my $length = sysread $pipe, my $discard, 4096;
            next if !defined($length) && $!{EINTR};
            defined $length or die "read wrapper output: $!\n";
            if (!$length) {
                $pipes->remove($pipe);
                close $pipe;
            }
        }
    }
}

sub check_exit {
    my ($deadline, $code, $events) = @_;
    await($deadline, \&reap_wrapper, 'wrapper did not exit');
    die "wrapper status $run->{status}, expected exit $code\n" unless $run->{status} == ($code << 8);
    my $out = $run->{out};
    die "incorrect exit.code (expected $code)\n" unless (read_file("$out/exit.code") // '') eq "$code\n";
    die "guardian was not reaped by wrapper after exit $code\n" if kill 0, $run->{guardian};
    die "unexpected last.txt after exit $code\n" unless (read_file("$out/last.txt") // '') eq "fake answer\n";
    die "unexpected events.jsonl after exit $code\n" unless (read_file("$out/events.jsonl") // '') eq $events;
}

sub check_killed_wrapper {
    my ($deadline) = @_;
    await($deadline, \&reap_wrapper, 'SIGKILL did not exit wrapper');
    die "expected wrapper SIGKILL status, got $run->{status}\n"
        unless WIFSIGNALED($run->{status}) && WTERMSIG($run->{status}) == SIGKILL;
    die "wrapper wrote exit.code despite SIGKILL\n" if length(read_file("$run->{out}/exit.code") // '');
}

$decoy = fork() // die "fork decoy: $!\n";
if (!$decoy) {
    setpgid(0, 0) or _exit(97);
    open STDIN, '<', '/dev/null' or _exit(97);
    open STDOUT, '>', '/dev/null' or _exit(97);
    open STDERR, '>', '/dev/null' or _exit(97);
    exec '/bin/sleep', '60' or _exit(98);
}
setpgid($decoy, $decoy);
my %decoy_info = process_info($decoy);
die "decoy is not in its own process group\n" unless $decoy_info{$decoy} && $decoy_info{$decoy}{group} == $decoy;

my $events = qq({"type":"fake"}\n);
launch('escalation', 'stubborn-grandchild');
ready();
my $start = now();
kill 'TERM', $run->{wrapper} or die "cancel recorded wrapper: $!\n";
usleep(150_000);
die "guardian exited on forwarded TERM before escalation\n" unless running($run->{guardian});
check_exit($start + 5, 137, $events);
die "wrapper escalated before the two-second TERM grace period\n" if now() - $start < 1.8;
await($start + 5, sub { !running($run->{fake}, $run->{sleep}) }, 'escalation left a surviving group member');
$run = undef;
print "ok - guardian ignores forwarded TERM, then escalation reaps it and preserves exit 137\n";

for my $mode (qw(grandchild stubborn)) {
    launch("lost-$mode", $mode, FAKE_INSPECT_FDS => 1);
    ready();
    for my $name (qw(fds gc.fds)) {
        my $fds = read_file("$run->{log}/$name") // '(missing)';
        die "$name inherited unexpected file descriptors: $fds\n" unless $fds eq '0 1 2';
    }
    my $start = now();
    kill 'KILL', $run->{wrapper} or die "kill recorded wrapper: $!\n";
    await_eof($start + 1);
    check_killed_wrapper($start + 1);
    die "guardian did not survive wrapper through output EOF\n" unless running($run->{guardian});
    if ($mode eq 'stubborn') {
        die "stubborn fake did not survive the TERM grace period\n" unless running($run->{fake});
    }
    my @pids = @{$run}{qw(fake sleep guardian)};
    await($start + ($mode eq 'stubborn' ? 5 : 3), sub { !running(@pids) }, "$mode group survived wrapper SIGKILL");
    my $elapsed = now() - $start;
    die "stubborn group bypassed the two-second TERM grace period\n" if $mode eq 'stubborn' && $elapsed < 1.8;
    die "guardian did not send TERM before cleaning up the group\n"
        if $mode eq 'grandchild' && (read_file("$run->{log}/signal") // '') ne 'TERM';
    die "decoy group was killed\n" unless running($decoy);
    printf "ok - wrapper SIGKILL cleared %s group in %.3fs; output reached EOF before guardian exit\n", $mode, $elapsed;
    $run = undef;
}

launch('normal', 'release-grandchild');
ready();
write_file("$run->{log}/release", 'released');
check_exit(now() + 3, 0, $events);
await_eof(now() + 1);
die "normal completion killed the background sleep\n" unless running($run->{sleep});
kill 'KILL', $run->{sleep} or die "cleanup recorded background sleep: $!\n";
await(now() + 1, sub { !running($run->{sleep}) }, 'background sleep survived test cleanup');
$run = undef;
print "ok - normal completion reaps guardian, preserves artifacts and leaves background sleep alive\n";

my %cancel_codes = (HUP => 129, INT => 130, QUIT => 131, TERM => 143);
my $max_forward_ms = 0;
for my $signal (qw(HUP INT QUIT TERM)) {
    launch("cancel-$signal", 'exit-cleanly', FAKE_RECORD_SIGNAL_AT => 1);
    ready();
    my $start = now();
    kill $signal, $run->{wrapper} or die "cancel recorded wrapper with $signal: $!\n";
    check_exit($start + 3, $cancel_codes{$signal}, $events);
    die "did not forward $signal to fake codex\n" unless (read_file("$run->{log}/signal") // '') eq $signal;
    my $received = read_file("$run->{log}/signal.at") // '';
    die "missing $signal forwarding timestamp\n" unless $received =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $received >= $start;
    my $forward_ms = 1000 * ($received - $start);
    $max_forward_ms = $forward_ms if $forward_ms > $max_forward_ms;
    await($start + 3, sub { !running($run->{fake}, $run->{sleep}) }, "$signal left a surviving group member");
    $run = undef;
}
printf "ok - HUP/INT/QUIT/TERM preserve cancellation codes and artifacts and reap guardian (max forwarding %.1fms)\n", $max_forward_ms;

# Pause the child-side join to put SIGKILL exactly before the parent check.
# Hold the guardian's TERM without stopping it. A stopped orphaned group can
# receive SIGHUP and SIGCONT from the kernel, masking a missing parent check.
write_file("$work/CxePauseJoin.pm", <<'MODULE');
package CxePauseJoin;
use strict;
use warnings;
use POSIX ();
sub await_release {
    my ($path) = @_;
    local $SIG{ALRM} = sub { POSIX::_exit(97) };
    alarm 5;
    select undef, undef, undef, 0.005 until -e $path;
    alarm 0;
}

my $is_guardian;
my $setpgid = \&POSIX::setpgid;
{
    no warnings 'redefine';
    *POSIX::setpgid = sub {
        my ($pid, $group) = @_;
        my $result = $setpgid->(@_);
        $is_guardian = 1 if $result && $pid == 0 && $group == 0;
        if ($result && $pid == 0 && $group > 1) {
            my $log = "$ENV{HOME}/fake";
            open my $joined, '>', "$log/joined.tmp" or die $!;
            print {$joined} "$$ $group\n" or die $!;
            close $joined or die $!;
            rename "$log/joined.tmp", "$log/joined" or die $!;
            await_release("$log/release-join");
        }
        return $result;
    };
}
*CORE::GLOBAL::kill = sub {
    my ($signal, @targets) = @_;
    await_release("$ENV{HOME}/fake/release-guardian")
        if $is_guardian && $signal eq 'TERM' && @targets == 1 && $targets[0] == -$$;
    return CORE::kill($signal, @targets);
};
1;
MODULE
launch('join-window', 'release', PERL5LIB => $work, PERL5OPT => '-MCxePauseJoin');
await(now() + 5, sub { -s "$run->{log}/joined" }, 'child did not enter the join window');
my ($child, $guardian) = (read_file("$run->{log}/joined") // '') =~ /\A([0-9]+) ([0-9]+)\n\z/;
die "invalid join-window PIDs\n" unless defined($child) && $child > 1 && $guardian > 1;
check_group($child, $guardian, undef);
kill 'KILL', $run->{wrapper} or die "kill wrapper during child join: $!\n";
check_killed_wrapper(now() + 1);
write_file("$run->{log}/release-join", 'released');
await(now() + 1, sub { -e "$run->{log}/calls" || !running($child) }, 'child did not exit after losing its parent');
die "child executed fake codex after losing its parent in the join window\n" if -e "$run->{log}/calls";
write_file("$run->{log}/release-guardian", 'released');
await(now() + 3, sub { !running($guardian) }, 'join-window guardian did not exit');
$run = undef;
print "ok - wrapper SIGKILL during child join stops the child before exec\n";

kill 'KILL', $decoy or die "cleanup recorded decoy: $!\n";
await(now() + 1, sub { waitpid($decoy, WNOHANG) == $decoy }, 'decoy did not exit');
$decoy = undef;
remove_tree($work, {error => \my $cleanup_errors});
die "remove guardian test artifacts: $work\n" if @$cleanup_errors;
print "ok - guardian test PID ledger has zero live wrapper, fake codex, sleep and guardian processes\n";
