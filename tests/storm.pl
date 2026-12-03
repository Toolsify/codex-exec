#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path);
use Fcntl qw(F_SETFD);
use File::Copy qw(copy);
use File::Path qw(make_path remove_tree);
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use IO::Select;
use POSIX qw(WNOHANG WIFEXITED WIFSIGNALED WEXITSTATUS WTERMSIG _exit);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC usleep);

my ($cxe, $rounds, $mode, $seed) = @ARGV;
$cxe = abs_path($cxe // "$Bin/../bin/cxe");
$rounds //= 24;
$mode //= 'all';
$seed //= 20261203;
my @modes = qw(tflood mixed single eflood);
my @signals = qw(TERM HUP INT QUIT);
my %code = (HUP => 129, INT => 130, QUIT => 131, TERM => 143);
die "usage: perl storm.pl [cxe [rounds [all|tflood|mixed|single|eflood [seed]]]]\n"
    unless defined $cxe && -x $cxe && $rounds =~ /\A[1-9][0-9]*\z/
        && ($mode eq 'all' || grep { $_ eq $mode } @modes) && $seed =~ /\A[0-9]+\z/;
srand $seed;
umask 077;
$| = 1;
my $tmp = abs_path($ENV{TMPDIR} // '/tmp') // '';
$tmp = '/tmp' unless $tmp =~ m{\A(?:/private)?/tmp/cx-};
my $work = tempdir('cx-storm-XXXXXXXX', DIR => $tmp);
my $bin = "$work/bin";
make_path($bin);
copy("$Bin/fake-codex", "$bin/codex") or die "copy fake codex: $!\n";
chmod 0700, "$bin/codex" or die "chmod fake codex: $!\n";

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub read_file {
    my ($path) = @_;
    open my $file, '<:raw', $path or return;
    return do { local $/; <$file> } // '';
}

sub read_pid {
    my ($path) = @_;
    my $pid = read_file($path);
    return $pid if defined $pid && $pid =~ /\A[1-9][0-9]*\z/ && $pid > 1;
    return;
}

sub live_pids {
    my (@pids) = grep { kill 0, $_ } @_;
    return unless @pids;
    open my $ps, '-|', '/bin/ps', '-o', 'pid=,stat=', '-p', join(',', @pids)
        or die "query recorded PIDs: $!\n";
    my @live;
    while (<$ps>) {
        push @live, $1 if /\A\s*([0-9]+)\s+([^Z\s])/;
    }
    close $ps; # ps can return 1 when all of these PIDs have already exited.
    return @live;
}

my $stop;
$SIG{$_} = sub { $stop = 1 } for @signals;
my $start = now();
my (%total, %statuses, %modes_done);
my $finished = 0;
for my $round (1 .. $rounds) {
    last if $stop;
    my $phase = $mode eq 'all' ? $modes[($round - 1) % @modes] : $mode;
    my $home = "$work/r$round";
    my $log = "$home/fake";
    my $out = "$home/out";
    make_path($log);
    # An inherited pipe writer keeps the reader from reaching EOF while any
    # member of this run, including a child that has yet to log its PID, lives.
    pipe my $lifeline, my $inherited or die "liveness pipe: $!\n";
    fcntl($inherited, F_SETFD, 0) or die "inherit liveness pipe: $!\n";
    my $pid;
    {
        # Both wrappers take over an inherited TERM ignore before reserving
        # artifacts. This lets eflood start at fork, before Perl loads.
        local $SIG{TERM} = 'IGNORE' if $phase eq 'eflood';
        $pid = fork() // die "fork storm wrapper: $!\n";
        if (!$pid) {
            close $lifeline;
            for my $signal (@signals) {
                next if $phase eq 'eflood' && $signal eq 'TERM';
                $SIG{$signal} = 'DEFAULT';
            }
            %ENV = (HOME => $home, TMPDIR => $home, PATH => "$bin:/usr/bin:/bin",
                    LC_ALL => 'C', FAKE_WAIT => 'grandchild');
            open STDIN, '<', '/dev/null' or _exit(99);
            open STDOUT, '>', "$home/wrapper.out" or _exit(99);
            open STDERR, '>', "$home/wrapper.err" or _exit(99);
            exec $cxe, '--out-dir', $out, 'wait' or _exit(99);
        }
    }
    close $inherited;
    my $liveness = IO::Select->new($lifeline);
    my ($status, @errors);
    my $reaped = sub {
        return 1 if defined $status;
        return 0 unless waitpid($pid, WNOHANG) == $pid;
        $status = $?;
        return 1;
    };
    my $ready = $phase eq 'single' ? "$out/task.md" : "$log/ready";
    my $deadline = now() + 5;
    if ($phase ne 'eflood') {
        while (!-s $ready && !($phase eq 'single' && -e $ready)
            && !$reaped->() && !$stop && now() < $deadline) {
            usleep($phase eq 'single' ? 100 : 500);
        }
    }
    my %sent;
    if ($phase ne 'eflood' && !-e $ready) {
        push @errors, 'not-ready';
    } else {
        usleep(int(rand(3001))) if $phase eq 'single';
        my $send = sub {
            my $sig = $phase eq 'mixed' || $phase eq 'single' ? $signals[int rand @signals] : 'TERM';
            $sent{$code{$sig}} = 1 if kill $sig, $pid;
        };
        $send->() unless $reaped->() || $stop;
        $deadline = now() + 4;
        until ($reaped->() || $stop || now() >= $deadline) {
            if ($phase eq 'single') { usleep(500) }
            else { $send->() }
        }
    }
    my $desc;
    if (!defined $status) {
        $desc = 'HANG';
        push @errors, $stop ? 'interrupted' : 'HANG';
        kill 'KILL', $pid;
        waitpid($pid, 0);
    } elsif (WIFSIGNALED($status)) {
        $desc = 'killed-' . WTERMSIG($status);
        push @errors, $desc;
    } else {
        $desc = 'exit-' . WEXITSTATUS($status);
        push @errors, 'unexpected-exit' unless WIFEXITED($status)
            && ($sent{WEXITSTATUS($status)} || (WEXITSTATUS($status) == 137 && %sent));
    }
    $statuses{$desc}++;

    my $record = read_file("$out/exit.code");
    if (!defined $record) { push @errors, 'missing-exit.code' }
    elsif ($record eq '') { push @errors, 'empty-exit.code' }
    elsif (defined $status && WIFEXITED($status) && $record ne WEXITSTATUS($status) . "\n") {
        push @errors, 'exit-mismatch';
    }

    # Give already-signalled grandchildren time to finish exiting, then use
    # only IDs written by this round's fake codex to inspect or clean up.
    $liveness->can_read(0.1);
    my ($leader, $grandchild) = map { read_pid("$log/$_") } qw(pid gc.pid);
    my @pids = grep { defined } ($leader, $grandchild);
    my @left = live_pids(@pids);
    $total{orphans} += @left;
    if (@left) {
        push @errors, 'orphan';
    }
    if (!$liveness->can_read(0) && defined $leader) {
        kill 'KILL', -$leader;
    }
    kill 'KILL', @left if @left;
    $liveness->can_read(1);
    my @remaining = live_pids(@pids);
    $total{residual} += @remaining;
    push @errors, 'residual' if @remaining;
    my $pipe_open = !$liveness->can_read(0);
    if ($pipe_open) {
        push @errors, 'open-liveness-pipe';
        $total{open_pipe}++;
    }
    $total{wrapper_ids}++;
    $total{fake_ids}++ if defined $leader;
    $total{sleep_ids}++ if defined $grandchild;
    close $lifeline;

    if (@errors) {
        $total{failures}++;
        $total{$_}++ for @errors;
        print "BAD mode=$phase round=$round wrapper=$pid fake=", $leader // '-',
            " sleep=", $grandchild // '-', " status=$desc @errors home=$home\n";
    }
    if (!@errors || $total{failures} > 20) {
        remove_tree($home, {error => \my $errors});
        die "remove passing-round artifacts: $home\n" if @$errors;
    }
    $finished++;
    $modes_done{$phase}++;
    last if @remaining || $pipe_open;
}
remove_tree($work) unless $total{failures};
printf "storm mode=%s seed=%d rounds=%d elapsed=%.2fs %s\n",
    $mode, $seed, $finished, now() - $start,
    join(' ', map { "$_=" . ($modes_done{$_} // 0) } @modes);
print "  $_=$statuses{$_}\n" for sort keys %statuses;
print '  checks ', join(' ', map { "$_=" . ($total{$_} // 0) }
    qw(failures killed-11 HANG empty-exit.code missing-exit.code orphans residual open_pipe)), "\n";
print '  ledger ', join(' ', map { "$_=" . ($total{$_} // 0) }
    qw(wrapper_ids fake_ids sleep_ids residual open_pipe)), "\n";
exit(($total{failures} || $finished != $rounds) ? 1 : 0);
