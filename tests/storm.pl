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
use POSIX qw(WNOHANG WIFEXITED WIFSIGNALED WEXITSTATUS WTERMSIG SIGKILL setpgid _exit);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC usleep);

my ($cxe, $rounds, $mode, $seed) = @ARGV;
$cxe = abs_path($cxe // "$Bin/../bin/cxe");
$rounds //= 24;
$mode //= 'all';
$seed //= 20261203;
my @modes = qw(tflood mixed single eflood);
my @kill_modes = qw(kill9 kill9-started kill9-ready);
my $kills_wrapper = grep { $_ eq $mode } @kill_modes;
my @signals = qw(TERM HUP INT QUIT);
my %code = (HUP => 129, INT => 130, QUIT => 131, TERM => 143);
die "usage: perl storm.pl [cxe [rounds [all|tflood|mixed|single|eflood|kill9|kill9-started|kill9-ready [seed]]]]\n"
    unless defined $cxe && -x $cxe && $rounds =~ /\A[1-9][0-9]*\z/
        && ($mode eq 'all' || $kills_wrapper || grep { $_ eq $mode } @modes)
        && $seed =~ /\A[0-9]+\z/;
srand $seed;
umask 077;
$| = 1;
my $tmp = abs_path($ENV{TMPDIR} // '/tmp') // '';
$tmp = '/tmp' unless $tmp =~ m{\A(?:/private)?/tmp/cx-};
my $work = tempdir('cx-storm-XXXXXXXX', DIR => $tmp);
my $bin = "$work/bin";
my @launch = ($cxe);
if (length($ENV{CXE_STORM_SANDBOX_PROFILE} // '')) {
    my $home = $ENV{CXE_STORM_SANDBOX_HOME} // die "missing storm sandbox HOME\n";
    unshift @launch, '/usr/bin/sandbox-exec', '-D', "TEST_HOME=$home", '-f', $ENV{CXE_STORM_SANDBOX_PROFILE};
}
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

sub record_fake_pids {
    my ($run) = @_;
    $run->{fake} //= read_pid("$run->{log}/pid");
    $run->{sleep} //= read_pid("$run->{log}/gc.pid");
    for my $pid (grep { defined } @{$run}{qw(fake sleep)}) {
        my $group = getpgrp($pid);
        next unless $group > 1;
        $run->{group} //= $group;
        $run->{guardian} //= $group if $group != $run->{wrapper}
            && (!defined($run->{fake}) || $group != $run->{fake});
    }
}

sub inspect_run {
    my ($run) = @_;
    record_fake_pids($run);
    my $wrapper = $run->{wrapper};
    # The wrapper starts in its own group. A child which has not yet logged
    # its ID can still be identified by that group, the run's private argv,
    # or the guardian title tied to this exact wrapper PID.
    open my $ps, '-|', '/bin/ps', '-axww', '-o', 'pid=,pgid=,stat=,command='
        or die "query process ledger: $!\n";
    my @processes;
    while (<$ps>) {
        next unless /\A\s*([0-9]+)\s+([0-9]+)\s+([^Z\s]\S*)\s+(.*)\z/s;
        my ($pid, $group, $command) = ($1, $2, $4);
        chomp $command;
        if ($command =~ /\Acxe-guardian \Q$wrapper\E(?:\s|\z)/ && $pid == $group) {
            $run->{guardian} = $pid;
            $run->{group} //= $group;
        } elsif (index($command, "--out-dir $run->{out} wait") >= 0
            || index($command, "-o $run->{out}/last.txt -") >= 0) {
            $run->{group} //= $group if $group != $wrapper;
        }
        push @processes, [$pid, $group];
    }
    close $ps or die "query process ledger: ps exited with $?\n";
    my %own_group = map { $_ => 1 } grep { defined } @{$run}{qw(wrapper group guardian)};
    my %own_pid = map { $_ => 1 } grep { defined } @{$run}{qw(fake sleep guardian)};
    return grep { ($own_group{$_->[1]} || $own_pid{$_->[0]}) && kill(0, $_->[0]) } @processes;
}

sub in_round_directory {
    my ($run, @pids) = @_;
    return unless @pids;
    my $home = $run->{home};
    return grep { (readlink("/proc/$_/cwd") // '') eq $home } @pids if $^O eq 'linux';
    open my $cwd, '-|', '/usr/sbin/lsof', '-nP', '-a', '-d', 'cwd', '-F', 'p', '-p', join(',', @pids), $home
        or die "verify working directory of recorded PIDs: $!\n";
    my @owned;
    while (<$cwd>) {
        push @owned, $1 if /\Ap([1-9][0-9]*)\n\z/;
    }
    close $cwd; # lsof returns 1 if all selected PIDs have already exited.
    return @owned;
}

sub clear_run {
    my ($liveness, $run, @left) = @_;
    # Check the same ledger again, including any children that had not yet
    # written their PID file before the first query.
    my $deadline = now() + 1;
    while (@left || !$liveness->can_read(0)) {
        # A process found while auditing can be signalled only after its
        # exact PID, PGID and kernel-recorded private working directory agree.
        my %groups = map { @$_ } @left;
        for my $pid (in_round_directory($run, sort keys %groups)) {
            kill 'KILL', $pid if getpgrp($pid) == $groups{$pid};
        }
        $liveness->can_read(0.025);
        @left = inspect_run($run);
        last if now() >= $deadline;
    }
    return @left;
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
    # An inherited writer keeps this pipe open through wrapper and fake CLI
    # startup, including the window before the fake logs its PID. The guardian
    # closes inherited descriptors and is audited separately.
    pipe my $lifeline, my $inherited or die "liveness pipe: $!\n";
    fcntl($inherited, F_SETFD, 0) or die "inherit liveness pipe: $!\n";
    my $pid;
    {
        # Reset in the harness *before* fork. An immediate signal can be
        # discarded by the kernel if a background shell supplied SIG_IGN.
        local @SIG{@signals};
        $SIG{$_} = 'DEFAULT' for @signals;
        # Both wrappers take over an inherited TERM ignore before reserving
        # artifacts. This lets eflood start at fork, before Perl loads.
        $SIG{TERM} = 'IGNORE' if $phase eq 'eflood';
        $pid = fork() // die "fork storm wrapper: $!\n";
        if (!$pid) {
            setpgid(0, 0) or _exit(99);
            close $lifeline;
            %ENV = (HOME => $home, TMPDIR => $home, PATH => "$bin:/usr/bin:/bin",
                    LC_ALL => 'C', FAKE_WAIT => 'grandchild');
            chdir $home or _exit(99);
            open STDIN, '<', '/dev/null' or _exit(99);
            open STDOUT, '>', "$home/wrapper.out" or _exit(99);
            open STDERR, '>', "$home/wrapper.err" or _exit(99);
            exec @launch, '--out-dir', $out, 'wait' or _exit(99);
        }
    }
    setpgid($pid, $pid); # The child also sets its group, before exec.
    close $inherited;
    my $run = {wrapper => $pid, out => $out, log => $log, home => $home};
    my $liveness = IO::Select->new($lifeline);
    my ($status, @errors);
    my $reaped = sub {
        return 1 if defined $status;
        return 0 unless waitpid($pid, WNOHANG) == $pid;
        $status = $?;
        return 1;
    };
    my $waits_for_artifact = $phase eq 'single' || $phase eq 'kill9-started';
    my $ready = $waits_for_artifact ? "$out/task.md" : "$log/ready";
    my $deadline = now() + 5;
    if ($phase ne 'eflood' && $phase ne 'kill9') {
        while (!-s $ready && !($waits_for_artifact && -e $ready)
            && !$reaped->() && !$stop && now() < $deadline) {
            usleep($waits_for_artifact ? 100 : 500);
        }
    }
    my %sent;
    my $killed_at;
    if ($phase ne 'eflood' && $phase ne 'kill9' && !-e $ready) {
        push @errors, 'not-ready';
    } elsif ($kills_wrapper) {
        usleep(int(rand(30001))) unless $phase eq 'kill9-ready';
        record_fake_pids($run);
        $killed_at = now();
        unless ($reaped->() || $stop) {
            kill 'KILL', $pid or push @errors, 'kill-wrapper';
        }
        while (!$reaped->() && !$stop && now() < $killed_at + 1) {
            usleep(1000);
        }
    } else {
        usleep(int(rand(3001))) if $phase eq 'single';
        record_fake_pids($run);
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
        my $deadline = now() + 1;
        usleep(1000) while !$reaped->() && now() < $deadline;
    } elsif (WIFSIGNALED($status)) {
        $desc = 'killed-' . WTERMSIG($status);
        push @errors, $desc unless $kills_wrapper && WTERMSIG($status) == SIGKILL;
    } else {
        $desc = 'exit-' . WEXITSTATUS($status);
        push @errors, 'unexpected-exit' unless !$kills_wrapper && WIFEXITED($status)
            && ($sent{WEXITSTATUS($status)} || (WEXITSTATUS($status) == 137 && %sent));
    }
    $statuses{$desc}++;

    my $record = read_file("$out/exit.code");
    if ($kills_wrapper) {
        push @errors, 'nonempty-exit.code' if defined($record) && length($record);
    } elsif (!defined $record) { push @errors, 'missing-exit.code' }
    elsif ($record eq '') { push @errors, 'empty-exit.code' }
    elsif (defined $status && WIFEXITED($status) && $record ne WEXITSTATUS($status) . "\n") {
        push @errors, 'exit-mismatch';
    }

    # Allow the fake and its grandchild to exit. The guardian closes this
    # inherited pipe, so we also audit its separately recorded PID.
    my $pipe_closed = $liveness->can_read(0.1);
    my @left;
    my @known = grep { defined } @{$run}{qw(fake sleep guardian)};
    my $known_exited = defined($run->{guardian}) && !grep { kill(0, $_) } @known;
    if ($kills_wrapper || !$pipe_closed || !$known_exited) {
        @left = inspect_run($run);
    }
    if (defined $killed_at && defined $run->{guardian}) {
        while (kill(0, $run->{guardian}) && now() < $killed_at + 2.8) {
            usleep(25000);
        }
        @left = inspect_run($run);
    }
    $total{orphans} += @left;
    push @errors, 'orphan' if @left;
    for my $kind (qw(fake sleep guardian)) {
        my $seen = $run->{$kind};
        next unless defined $seen;
        $total{"${kind}_ids"}++;
        $total{"${kind}_survivors"}++ if grep { $_->[0] == $seen } @left;
    }
    my @remaining;
    @remaining = clear_run($liveness, $run, @left) if @left || !$liveness->can_read(0);
    $total{residual} += @remaining;
    push @errors, 'residual' if @remaining;
    my $pipe_open = !$liveness->can_read(0);
    if ($pipe_open) {
        push @errors, 'open-liveness-pipe';
        $total{open_pipe}++;
    }
    $total{wrapper_ids}++;
    close $lifeline;

    if (@errors) {
        $total{failures}++;
        $total{$_}++ for @errors;
        print "BAD mode=$phase round=$round wrapper=$pid fake=", $run->{fake} // '-',
            " sleep=", $run->{sleep} // '-', " guardian=", $run->{guardian} // '-',
            " status=$desc @errors survivors=", join(',', map { $_->[0] } @left), " home=$home\n";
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
    join(' ', map { "$_=" . ($modes_done{$_} // 0) } ($kills_wrapper ? @kill_modes : @modes));
print "  $_=$statuses{$_}\n" for sort keys %statuses;
print '  checks ', join(' ', map { "$_=" . ($total{$_} // 0) }
    qw(failures killed-11 HANG empty-exit.code missing-exit.code nonempty-exit.code orphans residual open_pipe)), "\n";
print '  ledger ', join(' ', map { "$_=" . ($total{$_} // 0) }
    qw(wrapper_ids fake_ids sleep_ids guardian_ids fake_survivors sleep_survivors guardian_survivors residual open_pipe)), "\n";
exit(($total{failures} || $finished != $rounds) ? 1 : 0);
