use strict;
use warnings;
use JSON::PP qw(decode_json);

my ($repo) = @ARGV;
my $metadata_dir = "$repo/.claude-plugin";
opendir my $dir, $metadata_dir or die "open $metadata_dir: $!\n";
my @files = sort grep { $_ ne '.' && $_ ne '..' } readdir $dir;
closedir $dir;
die "expected only marketplace.json and plugin.json in $metadata_dir\n"
    unless "@files" eq 'marketplace.json plugin.json';

sub read_json {
    my ($name) = @_;
    my $path = "$metadata_dir/$name";
    open my $file, '<:raw', $path or die "open $path: $!\n";
    local $/;
    my $object = decode_json(<$file>);
    die "$path must contain a JSON object\n" unless ref($object) eq 'HASH';
    return $object;
}

sub check_name {
    my ($name, $expected) = @_;
    die "expected name $expected in plugin metadata\n"
        unless defined($name) && $name eq $expected
        && $name =~ /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
        && $name !~ /\A(?:(?:claude|anthropic)-|(?:inline|skills-dir|synced)\z)/;
}

sub check_description {
    my ($object, $label) = @_;
    my $description = $object->{description};
    die "$label must have a nonempty description\n"
        unless defined($description) && !ref($description) && $description =~ /\S/;
}

my $plugin = read_json('plugin.json');
check_name($plugin->{name}, 'cxe');
check_description($plugin, 'plugin.json');
die "plugin.json must omit version\n" if exists $plugin->{version};
die "plugin.json must name Toolsify as author\n"
    unless ref($plugin->{author}) eq 'HASH' && ($plugin->{author}{name} // '') eq 'Toolsify';
die "plugin.json must declare the public repository\n"
    unless ($plugin->{repository} // '') eq 'https://github.com/Toolsify/codex-exec';
die "plugin.json must declare the MIT license\n" unless ($plugin->{license} // '') eq 'MIT';
my $keywords = $plugin->{keywords};
die "plugin.json must declare the expected keywords\n"
    unless ref($keywords) eq 'ARRAY' && "@$keywords" eq 'codex claude-code cli';

my $marketplace = read_json('marketplace.json');
check_name($marketplace->{name}, 'codex-exec');
die "marketplace.json must name Toolsify as owner\n"
    unless ref($marketplace->{owner}) eq 'HASH' && ($marketplace->{owner}{name} // '') eq 'Toolsify';
die "marketplace.json must define metadata\n" unless ref($marketplace->{metadata}) eq 'HASH';
check_description($marketplace->{metadata}, 'marketplace metadata');
die "marketplace.json must omit version\n" if exists $marketplace->{version};
my $entries = $marketplace->{plugins};
die "marketplace.json must contain one plugin entry\n"
    unless ref($entries) eq 'ARRAY' && @$entries == 1 && ref($entries->[0]) eq 'HASH';
my $entry = $entries->[0];
check_name($entry->{name}, $plugin->{name});
check_description($entry, 'marketplace plugin entry');
die "marketplace plugin must use ./ as its source\n" unless ($entry->{source} // '') eq './';
die "marketplace plugin entry must omit version\n" if exists $entry->{version};
print "ok - plugin and marketplace metadata match the expected manifests\n";

open my $command, '<:encoding(UTF-8)', "$repo/commands/cxe.md" or die "open commands/cxe.md: $!\n";
my $markdown = do { local $/; <$command> };
close $command or die "close commands/cxe.md: $!\n";
my ($frontmatter, $body) = $markdown =~ /\A---\n(.*?)\n---\n(.*)\z/s;
my $expected_frontmatter = <<'FRONTMATTER';
description: Run a task with local cxe and review the changes after Codex finishes
argument-hint: "[options] [--task-file FILE | task text] [-- native args...]"
allowed-tools: Bash
disable-model-invocation: true
FRONTMATTER
die "cxe command must declare the expected frontmatter\n"
    unless defined($frontmatter) && "$frontmatter\n" eq $expected_frontmatter;
die "cxe command must document how to invoke /cxe:cxe manually\n"
    unless index($body, 'The user manually invoked the plugin command `/cxe:cxe`.') >= 0
    && $body =~ /^\/cxe:cxe /m;
die "cxe command must use a single background Bash call\n"
    unless index($body, 'Use a single Bash tool call to launch the task with `run_in_background: true`.') >= 0;
die "cxe command must stop immediately on failure and prohibit fallback\n"
    unless index($body, 'If the command fails, stop immediately') >= 0
    && index($body, 'Do not retry, change arguments and run again, or fall back to `codex` or the official plugin.') >= 0;
die "cxe command must pass the user input through its arguments placeholder\n"
    unless $body =~ /^\$ARGUMENTS\n\z/m;
print "ok - command frontmatter, manual invocation and stop-on-failure instructions are present\n";

my @executables = qw(bin/cxe install.sh tests/fake-codex);
open my $git, '-|', '/usr/bin/git', '-C', $repo, 'ls-files', '--stage', '--', @executables
    or die "git ls-files: $!\n";
my %indexed;
while (<$git>) {
    $indexed{$1} = 1 if /\A100755 [0-9a-f]+ 0\t(.+)\n\z/;
}
close $git or die "git ls-files failed\n";
for my $path (@executables) {
    die "$path must be tracked with mode 100755\n" unless $indexed{$path};
}
print "ok - wrapper, installer and fake CLI are tracked as executables\n";
