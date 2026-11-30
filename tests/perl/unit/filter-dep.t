#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json);

my $dir = tempdir(CLEANUP => 1);
my $script = "src/perl/filter-dep.pl";

# Same shape as data/departments.json: display-name keys -> arrayref of members.
my $map = {
    'Engineering & Technology'  => ['Engineering', 'Backend'],
    'Sales, GTM & Partnerships' => ['Sales'],
};
my $mapfile = "$dir/dep.json";
open my $mh, '>', $mapfile or die $!;
print $mh encode_json($map);
close $mh;

# 5 columns; col 5 is the value to filter on.
#
# Rows 1-5: branch-1 shape (raw member names, unknowns, empty).
# Rows 6-8: branch-2 shape (already-normalized group slugs, as produced by
#           guess-dep.pl in column 14). These catch the "slug not registered
#           in %Group" bug.
my @rows = (
    ['1', 'Engineering'],               # member of Eng&Tech
    ['2', 'backend'],                   # member, case-insensitive
    ['3', 'Sales'],                     # member of Sales
    ['4', 'Mystery'],                   # unknown
    ['5', ''],                          # empty -> unknown
    ['6', 'engineering-technology'],    # slug of Eng&Tech
    ['7', 'sales-gtm-partnerships'],    # slug of Sales
    ['8', 'mystery-slug'],              # unknown slug
);
my $in = join("\n", map {
    my ($id, $dep) = @$_;
    join(',', 'ats', 'Co', $id, 'Title', $dep)
} @rows) . "\n";

my $infile = "$dir/in.csv";
open my $fh, '>', $infile or die $!; print $fh $in; close $fh;

# Run filter-dep.pl, return (exit_code, surviving ids in order).
sub run_filter {
    my ($g) = @_;
    my $quoted_g = "'" . $g . "'";
    my $errfile = "$dir/err.txt";
    my $cmd = "perl $script -dep $mapfile -g $quoted_g -c 5 < $infile 2>$errfile";
    my $out = qx{$cmd};
    my $rc  = $? >> 8;
    if ($rc != 0) {
        open my $eh, '<', $errfile or die $!;
        local $/; diag("stderr from: $cmd\n" . <$eh>);
        close $eh;
    }
    return ($rc, map { (split /,/)[2] } grep { /\S/ } split /\n/, $out);
}

# --- Mode 1: keep members AND slug of "Engineering & Technology" ----------
my ($rc1, @ids1) = run_filter('Engineering & Technology');
is($rc1, 0, '-g group: exits 0');
is_deeply(\@ids1, [qw(1 2 6)],
    '-g group: kept member Engineering, member backend, slug engineering-technology');

# --- Mode 2: keep rows NOT in any known group -----------------------------
my ($rc2, @ids2) = run_filter('');
is($rc2, 0, "-g '': exits 0");
is_deeply(\@ids2, [qw(4 5 8)],
    "-g '': kept Mystery, empty, mystery-slug; dropped members AND slugs of known groups");

done_testing;
