#!/usr/bin/env perl
# Leaves in the working copy only the tests of one shard, so that a CI machine compiles and runs just its part.
# Compiling the tests is most of the work: splitting only the run would make every machine wait for all of it.
#
#   scripts/test-shard.pl --check 4   says how the tests are divided in 4, and changes nothing
#   scripts/test-shard.pl 2/4         empties the test files that shard 2 of 4 does not need (CI only)
#
# Every test file belongs to exactly one shard. A file with helpers that another shard uses is compiled there too,
# and its tests run twice. The names are found by reading the text, and in doubt the file stays: at worst a shard
# compiles too much. A helper that was missed is a compile error, never a test that quietly did not run.
# It prints `tests=<n>`: how many tests the shard must have at least. The workflow checks it.
use strict;
use warnings;
use File::Find;

my @targets = qw(VersaillesCoreTests VersaillesPlatformTests VersaillesProvidersTests VersaillesRuntimeTests);

my ($check, $index, $count);
if (@ARGV == 2 && $ARGV[0] eq '--check' && $ARGV[1] =~ /^[1-9]\d*$/) { ($check, $count) = (1, $ARGV[1]) }
elsif (@ARGV == 1 && $ARGV[0] =~ m{^([1-9]\d*)/([1-9]\d*)$} && $1 <= $2) { ($index, $count) = ($1, $2) }
else { die "usage: test-shard.pl --check <count> | <index>/<count>\n" }
die "test-shard: run it from the root of the repository\n" unless -f 'Package.swift';
die "test-shard: this empties test files, so it only runs in CI\n" unless $check || ($ENV{CI} // '') eq 'true';

my (%text, @files);
for my $target (@targets) {
    die "test-shard: no folder Tests/$target\n" unless -d "Tests/$target";
    my @found;
    # Emptying a link would empty the file it points to.
    find({ no_chdir => 1, wanted => sub { die "test-shard: $_ is a link\n" if -l; push @found, $_ if -f && /\.swift$/ } },
        "Tests/$target");
    push @files, sort @found;
}
for my $file (@files) {
    open my $in, '<', $file or die "test-shard: $file: $!\n";
    local $/;
    $text{$file} = <$in>;
}

# Neighbours in path order stay together, since a folder shares its helpers. The shards get the same share of text,
# except the first, which gets less: in the workflow it also makes the checks that need no test.
my $first_share = 0.85;
my $total = 0;
$total += length $text{$_} for @files;
die "test-shard: the tests have no text; was this copy divided before?\n" unless $total;
my $share = $total / ($count - 1 + $first_share);
my (%shard, $before);
$before = 0;
for my $file (@files) {
    my $middle = $before + length($text{$file}) / 2;
    $shard{$file} = $middle < $first_share * $share ? 1 : 2 + int(($middle - $first_share * $share) / $share);
    $shard{$file} = $count if $shard{$file} > $count;    # an empty file at the very end
    $before += length $text{$file};
}

# What a file offers to the others of its target: the names it declares at file scope, used as a word, and the members
# of its extensions, used after a dot or before a parenthesis. Comments do not count, on either side.
# An operator, a subscript, an initializer or a conformance is used without its name: a file that offers one is always
# compiled, because without it the code of another file could still compile and mean something else.
my (%offers, %needs, %always);
for my $file (@files) {
    my ($target) = $file =~ m{^Tests/([^/]+)};
    my $in_extension = 0;
    for my $line (my @lines = split /\n/, $text{$file}) {
        $in_extension = 0 if $line =~ /^\}/;
        $line =~ s{(?:^|\s)//.*}{};
        next if $line =~ /\b(?:private|fileprivate)\b(?!\(set\))/;
        if ($line =~ /^(?:@\w+(?:\([^)]*\))? +)*(?:public |package |nonisolated )*extension\b([^{]*)/) {
            $in_extension = 1;
            $always{$file} = 1 if $1 =~ /:/;
        }
        $always{$file} = 1 if $line =~ /\bfunc +[^\w\s`(]/ || $line =~ /^(?:(?:pre|in|post)fix )?operator\b/
            || $in_extension && $line =~ /^\s+(?:@\S+ +)*(?:[a-z]+ +)*(?:init|subscript)\b/;
        next unless $line =~ /^(\s*)(?:@\S+ +)*(?:[a-z]+(?:\(set\))? +)*?(?:struct|class|actor|enum|protocol|typealias|func|let|var|case|macro) +`?(\w+)/;
        if ($1 eq '') { $offers{"$target $2"}{$file} = 1 }
        elsif ($in_extension) { $offers{"$target .$2"}{$file} = 1 }
    }
}
for my $file (@files) {
    my ($target) = $file =~ m{^Tests/([^/]+)};
    (my $code = $text{$file}) =~ s{^\s*//.*$}{}mg;
    my %used = map { $_ => 1 } $code =~ /\b([A-Za-z_]\w*)\b/g;
    $used{".$_"} = 1 for $code =~ /\.([A-Za-z_]\w*)\b/g, $code =~ /\b([A-Za-z_]\w*)\(/g;
    for my $name (keys %used) { $needs{$file}{$_} = 1 for keys %{ $offers{"$target $name"} || {} } }
}

sub kept {
    my ($wanted) = @_;
    my %kept = map { $_ => 1 } grep { $shard{$_} == $wanted || $always{$_} } @files;
    my @todo = sort keys %kept;
    while (defined(my $file = shift @todo)) {
        for my $needed (keys %{ $needs{$file} }) { push @todo, $needed unless $kept{$needed}++ }
    }
    return \%kept;
}

# Tests inside `#if` may not exist on this system, so they are not promised.
sub promised {
    my ($depth, $tests) = (0, 0);
    for my $line (split /\n/, $text{ $_[0] }) {
        if ($line =~ /^\s*#if\b/) { $depth++ } elsif ($line =~ /^\s*#endif\b/) { $depth-- }
        elsif (!$depth && $line =~ /^\s*(?:@\w+\s+)*\@Test\b/) { $tests++ }
    }
    return $tests;
}

for my $wanted ($check ? 1 .. $count : $index) {
    my $kept = kept($wanted);
    my ($own, $bytes, $tests) = (0, 0, 0);
    for my $file (@files) {
        next unless $kept->{$file};
        $own++ if $shard{$file} == $wanted;
        $bytes += length $text{$file};
        $tests += promised($file);
    }
    printf STDERR "shard %d/%d: %d files of its own, %d kept for them, %.0f%% of the text\n",
        $wanted, $count, $own, keys(%$kept) - $own, 100 * $bytes / $total;
    if ($check) { next }
    for my $file (@files) {
        next if $kept->{$file};
        # Emptied, not deleted: a target with no file at all is an error for SwiftPM.
        open my $out, '>', $file or die "test-shard: $file: $!\n";
        close $out;
    }
    print "tests=$tests\n";
}
