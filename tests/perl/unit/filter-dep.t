#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json);

my $dir = tempdir(CLEANUP => 1);
my $script = "src/perl/filter-dep.pl";

# department map: group -> arrayref of member names (as filterdep.pl expects).
my $map = {
    'Engineering & Technology' => ['Engineering', 'Backend'],
    'Sales'                    => ['Sales'],
};
my $mapfile = "$dir/dep.json";
open my $mh, '>', $mapfile or die $!;
print $mh encode_json($map);
close $mh;

# 5 columns; col 5 is department.
my @rows = (
    ['1', 'Engineering'],  # in Eng&Tech
    ['2', 'backend'],      # in Eng&Tech (case-insensitive via norm)
    ['3', 'Sales'],        # in Sales
    ['4', 'Mystery'],      # in no group
    ['5', ''],             # empty -> in no group
);
my $in = join("\n", map {
    my ($id, $dep) = @$_;
    join(',', 'ats', 'Co', $id, 'Title', $dep)
} @rows) . "\n";

my $infile = "$dir/in.csv";
open my $fh, '>', $infile or die $!; print $fh $in; close $fh;

# Mode 1: keep members of "Engineering & Technology".
my $out1 = qx{perl $script -dep $mapfile -g 'Engineering & Technology' -c 5 < $infile};
is($? >> 8, 0, '-g group: exits 0');
my @ids1 = map { (split /,/)[2] } grep { /\S/ } split /\n/, $out1;
is_deeply(\@ids1, ['1', '2'], '-g group: kept Engineering + backend, dropped Sales/Mystery/empty');

# Mode 2: keep rows NOT in any group.
my $out2 = qx{perl $script -dep $mapfile -g '' -c 5 < $infile};
is($? >> 8, 0, "-g '': exits 0");
my @ids2 = map { (split /,/)[2] } grep { /\S/ } split /\n/, $out2;
is_deeply(\@ids2, ['4', '5'], "-g '': kept Mystery + empty, dropped known groups");

done_testing;
