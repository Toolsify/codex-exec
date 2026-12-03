use strict;
use warnings;
use File::Path qw(make_path);
use POSIX qw(SIGTERM WNOHANG WIFSIGNALED WTERMSIG);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

# Fork directly. Shells may make background commands inherit an ignored SIGINT.
my ($stage, $signal, $cxe, $out, $expected) = @ARGV;
my $mode = $ENV{FAKE_WAIT} // '';
my $stubborn = $mode eq 'stubborn' || $mode eq 'stubborn-grandchild';
my ($ignored) = $stage =~ /\Aignore-(HUP|INT|QUIT)\z/;
$ignored = 'HUP' if $stage eq 'nohup';
my ($pid, $fake_pid, $grandchild_pid, $log);

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub until_deadline {
    my ($deadline, $done, $interval) = @_;
    do {
        return 1 if $done->();
        select undef, undef, undef, $interval // 0.025;
    } while now() < $deadline;
    return 0;
}

sub read_pid {
    my ($path) = @_;
    open my $file, '<', $path or return;
    my $id = <$file>;
    return $id if defined $id && $id =~ /\A[0-9]+\z/ && $id > 1;
    return;
}

sub launch {
    my ($home, $output) = @_;
    $log = "$home/fake";
    pipe my $reader, my $writer or die $!;
    $pid = fork() // die $!;
    if (!$pid) {
        $SIG{INT} = $SIG{TERM} = $SIG{HUP} = $SIG{QUIT} = 'DEFAULT';
        # Also inherit an ignored TERM to verify the wrapper always takes it over.
        $SIG{$ignored} = $SIG{TERM} = 'IGNORE' if defined $ignored;
        $ENV{HOME} = $home;
        close $writer;
        open STDIN, '<&', $reader or die $!;
        open STDOUT, '>', "$home/wrapper.out" or die $!;
        open STDERR, '>', "$home/wrapper.err" or die $!;
        my @task = $stage eq 'stdin' ? () : ('wait');
        exec $cxe, '--out-dir', $output, @task or die $!;
    }
    close $reader;
    return $writer;
}

END {
    local $?;
    if (defined $log && $stage ne 'stdin') {
        $grandchild_pid //= read_pid("$log/gc.pid");
        $fake_pid //= read_pid("$log/pid");
        kill 'KILL', $grandchild_pid if $grandchild_pid;
        kill 'KILL', $fake_pid if $fake_pid;
    }
    if ($pid) {
        kill 'KILL', $pid;
        until_deadline(now() + 1, sub { waitpid($pid, WNOHANG) != 0 });
    }
}

sub await_ready {
    my ($output) = @_;
    if ($stage eq 'stdin') {
        until_deadline(now() + 5, sub { -s "$output/task.md" })
            or die "did not reach stdin capture\n";
        return;
    }
    until_deadline(now() + 5, sub { -s "$log/ready" && ($fake_pid = read_pid("$log/pid")) })
        or die "fake codex did not start\n";
    if ($mode eq 'grandchild' || $stubborn || $mode eq 'exit-cleanly') {
        $grandchild_pid = read_pid("$log/gc.pid") or die "missing fake grandchild pid\n";
        kill 0, $grandchild_pid or die "fake grandchild did not start\n";
    }
}

sub check_inherited_ignore {
    kill $ignored, $pid or die "send $ignored to wrapper: $!\n";
    select undef, undef, undef, 0.1;
    if (waitpid($pid, WNOHANG) == $pid) {
        my $status = $?;
        $pid = undef;
        die "wrapper exited with status $status despite inherited $ignored ignore\n";
    }
    kill 0, $fake_pid or die "fake codex did not survive a $ignored sent to wrapper\n";
    kill $ignored, $fake_pid or die "send $ignored to fake codex: $!\n";
    select undef, undef, undef, 0.1;
    kill 0, $fake_pid or die "fake codex did not inherit $ignored ignore\n";
    die "fake codex handled $ignored despite inherited ignore\n" if -e "$log/signal";
}

sub check_run {
    my ($home, $output, $round) = @_;
    my $writer = launch($home, $output);
    syswrite $writer, 'incomplete task' if $stage eq 'stdin';
    await_ready($output);
    check_inherited_ignore() if defined $ignored;
    my $start = now();
    if (defined $ignored && $signal eq $ignored) {
        open my $release, '>', "$log/release" or die "release fake codex: $!\n";
        close $release or die "close release file: $!\n";
    } else {
        kill $signal, $pid or die "signal wrapper: $!\n";
        if ($stage eq 'repeat') {
            for (1 .. 2) {
                select undef, undef, undef, 0.15;
                kill $signal, $pid or die "repeat SIG$signal to wrapper: $!\n";
            }
        }
    }
    my $status;
    until_deadline($start + 7, sub {
        if (waitpid($pid, WNOHANG) == $pid) {
            $status = $?;
            $pid = undef;
            return 1;
        }
        kill $signal, $pid if $round;
        return 0;
    }, $round ? 0.0002 : undef)
        or die "wrapper did not exit within seven seconds of SIG$signal\n";
    my $elapsed = now() - $start;
    my $after = $round ? " in burst round $round" : '';
    open my $exit_code, '<', "$output/exit.code" or die "open exit.code$after: $!\n";
    my $recorded = <$exit_code> // '';
    die "empty exit.code$after (wrapper status $status)\n" if $recorded eq '';
    chomp $recorded;
    die "exit.code $recorded$after, expected $expected\n" unless $recorded eq $expected;
    my $died_from_term = $round && WIFSIGNALED($status) && WTERMSIG($status) == SIGTERM;
    die "unexpected wrapper status $status$after, expected exit $expected\n"
        unless $status == ($expected << 8) || $died_from_term;
    if ($stubborn || $stage eq 'repeat') {
        die "expected about two seconds before escalation, got ${elapsed}s\n" unless $elapsed >= 1.8;
    }
    if ($stage eq 'repeat') {
        open my $terms, '<', "$log/terms" or die "read TERM count: $!\n";
        my @received = <$terms>;
        die 'fake codex received ' . scalar(@received) . " TERMs, expected 1\n"
            unless @received == 1 && $received[0] eq "TERM\n";
    }
    die "fake codex survived wrapper$after\n" if $fake_pid && kill 0, $fake_pid;
    if ($grandchild_pid) {
        until_deadline($start + 7.5, sub { !kill(0, $grandchild_pid) })
            or die "fake grandchild survived wrapper\n";
    }
    ($fake_pid, $grandchild_pid, $log) = ();
    printf "# process group escalation completed in %.2fs\n", $elapsed if $stubborn;
}

if ($stage eq 'late') {
    # Perl runs END blocks after cxe has finalized its artifacts and called exit.
    # Scope the injected signal to the wrapper even though the fake CLI uses Perl too.
    open my $module, '>', "$ENV{HOME}/CxeLateSignal.pm" or die "create END test module: $!\n";
    print {$module} <<'MODULE';
package CxeLateSignal;
END {
    if ($0 eq $ENV{CXE_TEST_WRAPPER}) {
        open my $marker, '>', "$ENV{HOME}/late-signal" or die $!;
        print {$marker} "sent\n" or die $!;
        close $marker or die $!;
        kill 'TERM', $$ or die $!;
    }
}
1;
MODULE
    close $module or die "close END test module: $!\n";
    local $ENV{PERL5LIB} = $ENV{HOME};
    local $ENV{PERL5OPT} = '-MCxeLateSignal';
    local $ENV{CXE_TEST_WRAPPER} = $cxe;
    my $status = system {$cxe} $cxe, '--out-dir', $out, 'late signal';
    open my $exit_code, '<', "$out/exit.code" or die "open exit.code: $!\n";
    my $recorded = <$exit_code> // '';
    chomp $recorded;
    die "late signal recorder did not run\n" unless -s "$ENV{HOME}/late-signal";
    die "late signal changed wrapper status to $status (exit.code $recorded)\n"
        unless $status == 0 && $recorded eq '0';
} elsif ($stage eq 'burst') {
    my $rounds = 100;
    # Reserve the final second of the 20-second budget for END cleanup.
    local $SIG{ALRM} = sub { die "burst reached its time limit\n" };
    alarm 19;
    for my $round (1 .. $rounds) {
        my $home = "$ENV{HOME}/burst-$round";
        make_path("$home/fake");
        check_run($home, "$home/out", $round);
    }
    alarm 0;
    print "# burst completed $rounds rounds\n";
} else {
    check_run($ENV{HOME}, $out);
}
