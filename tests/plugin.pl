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

my $marketplace = read_json('marketplace.json');
check_name($marketplace->{name}, 'cx-local');
die "marketplace.json must name xi as owner\n"
    unless ref($marketplace->{owner}) eq 'HASH' && ($marketplace->{owner}{name} // '') eq 'xi';
my $entries = $marketplace->{plugins};
die "marketplace.json must contain one plugin entry\n"
    unless ref($entries) eq 'ARRAY' && @$entries == 1 && ref($entries->[0]) eq 'HASH';
my $entry = $entries->[0];
check_name($entry->{name}, $plugin->{name});
check_description($entry, 'marketplace plugin entry');
die "marketplace plugin must use ./ as its source\n" unless ($entry->{source} // '') eq './';

open my $git, '-|', '/usr/bin/git', '-C', $repo, 'ls-files', '--stage', '--', 'bin/cxe'
    or die "git ls-files: $!\n";
my $index_entry = <$git>;
close $git or die "git ls-files failed\n";
die "bin/cxe must be tracked with mode 100755\n"
    unless defined($index_entry) && $index_entry =~ /\A100755 [0-9a-f]+ 0\tbin\/cxe\n\z/;
print "ok - plugin and marketplace metadata parse and bin/cxe is tracked as executable\n";
