use strict;
use warnings;
use POSIX qw(WNOHANG);

# Fork directly. Shells may make background commands inherit an ignored SIGINT.
my ($stage, $signal, $cxe, $out) = @ARGV;
pipe my $reader, my $writer or die $!;
my $pid = fork() // die $!;
if (!$pid) {
    $SIG{INT} = $SIG{TERM} = 'DEFAULT';
    close $writer;
    open STDIN, '<&', $reader or die $!;
    open STDOUT, '>', "$ENV{HOME}/wrapper.out" or die $!;
    open STDERR, '>', "$ENV{HOME}/wrapper.err" or die $!;
    my @task = $stage eq 'child' ? ('wait') : ();
    exec $cxe, '--out-dir', $out, @task or die $!;
}
close $reader;
syswrite $writer, 'incomplete task' if $stage eq 'stdin';
my $fake_pid;
END {
    kill 'KILL', $fake_pid if $fake_pid;
    if ($pid) { kill 'KILL', $pid; waitpid($pid, 0) }
}
sub pause_briefly { select undef, undef, undef, 0.025 }
my $ready = $stage eq 'stdin' ? "$out/task.md" : "$ENV{HOME}/fake/pid";
for (1..320) { last if -s $ready; pause_briefly() }
die "did not reach stage $stage" unless -s $ready;
if ($stage eq 'child') {
    open my $fh, '<', $ready or die $!;
    my $id = <$fh>;
    die 'invalid fake pid' unless $id =~ /^\d+$/ && $id > 1;
    $fake_pid = $id;
}
kill $signal, $pid or die "signal wrapper: $!";
for (1..320) {
    if (waitpid($pid, WNOHANG) == $pid) {
        my $status = $?;
        $pid = 0;
        my $code = $signal eq 'TERM' ? 143 : 130;
        die "unexpected wrapper status $status" unless $status == ($code << 8);
        last;
    }
    pause_briefly();
}
die 'wrapper did not exit' if $pid;
die 'fake codex survived wrapper' if $fake_pid && kill 0, $fake_pid;
$fake_pid = undef;
