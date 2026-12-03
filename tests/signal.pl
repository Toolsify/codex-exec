use strict;
use warnings;
use POSIX qw(WNOHANG);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

# Fork directly. Shells may make background commands inherit an ignored SIGINT.
my ($stage, $signal, $cxe, $out, $expected) = @ARGV;
my $mode = $ENV{FAKE_WAIT} // '';
my $log = "$ENV{HOME}/fake";
my ($fake_pid, $grandchild_pid);
my $finished;

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub until_deadline {
    my ($deadline, $done) = @_;
    do {
        return 1 if $done->();
        select undef, undef, undef, 0.025;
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

pipe my $reader, my $writer or die $!;
my $pid = fork() // die $!;
if (!$pid) {
    $SIG{INT} = $SIG{TERM} = $SIG{HUP} = $SIG{QUIT} = 'DEFAULT';
    close $writer;
    open STDIN, '<&', $reader or die $!;
    open STDOUT, '>', "$ENV{HOME}/wrapper.out" or die $!;
    open STDERR, '>', "$ENV{HOME}/wrapper.err" or die $!;
    my @task = $stage eq 'child' ? ('wait') : ();
    exec $cxe, '--out-dir', $out, @task or die $!;
}
close $reader;
syswrite $writer, 'incomplete task' if $stage eq 'stdin';
END {
    if (!$finished && $stage eq 'child') {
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

if ($stage eq 'stdin') {
    until_deadline(now() + 5, sub { -s "$out/task.md" })
        or die "did not reach stdin capture\n";
} else {
    until_deadline(now() + 5, sub { -s "$log/ready" && ($fake_pid = read_pid("$log/pid")) })
        or die "fake codex did not start\n";
    if ($mode eq 'grandchild' || $mode eq 'stubborn') {
        $grandchild_pid = read_pid("$log/gc.pid") or die "missing fake grandchild pid\n";
        kill 0, $grandchild_pid or die "fake grandchild did not start\n";
    }
}

my $start = now();
kill $signal, $pid or die "signal wrapper: $!\n";
my $status;
until_deadline($start + 7, sub {
    if (waitpid($pid, WNOHANG) == $pid) {
        $status = $?;
        $pid = 0;
        return 1;
    }
    return 0;
}) or die "wrapper did not exit within seven seconds of SIG$signal\n";
my $elapsed = now() - $start;
die "unexpected wrapper status $status, expected exit $expected\n" unless $status == ($expected << 8);
if ($mode eq 'stubborn') {
    die "expected about two seconds before escalation, got ${elapsed}s\n" unless $elapsed >= 1.8;
}
die "fake codex survived wrapper\n" if $fake_pid && kill 0, $fake_pid;
if ($grandchild_pid) {
    until_deadline($start + 7.5, sub { !kill(0, $grandchild_pid) })
        or die "fake grandchild survived wrapper\n";
}
$finished = 1;
printf "# process group escalation completed in %.2fs\n", $elapsed if $mode eq 'stubborn';
