#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);

my $dir = tempdir(CLEANUP => 1);
my $script = "src/perl/filter-loc.pl";

# 13 columns; col 8 is location. One row per interesting case.
my @rows = (
    ['1', 'Germany'],        # keep (regex)
    ['2', 'Remote'],         # keep (regex, case-insensitive)
    ['3', ''],               # keep (empty)
    ['4', 'United States'],  # drop
    ['5', 'germany'],        # keep (case-insensitive)
);
my $in = join("\n", map {
    my ($id, $loc) = @$_;
    join(',', 'ats', 'Co', $id, 'Title', 'Eng', 'Team', 'ft', $loc, 'false', 'onsite', '2026-11-01T00:00:00+00:00', 'u', '1')
} @rows) . "\n";

my $infile = "$dir/in.csv";
open my $fh, '>', $infile or die $!; print $fh $in; close $fh;

my $out = qx{perl $script -c 8 -m 'germany|remote' < $infile};
is($? >> 8, 0, 'exits 0');

my @lines = grep { /\S/ } split /\n/, $out;
is(scalar @lines, 4, 'kept 4 of 5 rows');

# Assert which ids survived, in order.
my @ids = map { (split /,/)[2] } @lines;
is_deeply(\@ids, ['1', '2', '3', '5'], 'correct ids kept: Germany, Remote, empty, germany');

# At the end of filter-loc.t, before done_testing:
my $out2 = qx{perl $script -c 8 -m 'united-states' < $infile 2>$dir/err2.txt};
my @ids2 = map { (split /,/)[2] } grep { /\S/ } split /\n/, $out2;
is_deeply(\@ids2, ['3', '4'], "multi-word regex: empty + 'United States'");

done_testing;
