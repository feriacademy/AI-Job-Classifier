#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use DateTime;
use DateTime::Format::ISO8601;

my $dir = tempdir(CLEANUP => 1);
my $script = "src/perl/filter-time.pl";

# Build two ISO8601 timestamps relative to now (UTC).
my $now    = DateTime->now(time_zone => 'UTC');
my $recent = $now->clone->subtract(days => 10);
my $old    = $now->clone->subtract(days => 400);

# 13 columns; col 11 is publishedAt.
my $row = sub {
    my ($id, $ts) = @_;
    return join(',', 'ats', 'Co', $id, 'Title', 'Eng', 'Team', 'ft', 'Berlin', 'false', 'onsite', $ts, 'http://x', '1');
};

my $in = join("\n",
    $row->('1', $recent->strftime('%Y-%m-%dT%H:%M:%S+00:00')),  # keep
    $row->('2', $old->strftime('%Y-%m-%dT%H:%M:%S+00:00')),     # drop
    $row->('3', $recent->strftime('%Y-%m-%dT%H:%M:%S+00:00')),  # keep
) . "\n";

my $infile = "$dir/in.csv";
open my $fh, '>', $infile or die $!;
print $fh $in;
close $fh;

my $out = qx{perl $script -c 11 -d 180 < $infile};
is($? >> 8, 0, 'exits 0');

my @lines = grep { /\S/ } split /\n/, $out;
is(scalar @lines, 2, 'kept exactly the 2 recent rows');
like($lines[0], qr/^ats,Co,1,/, 'kept row id 1 (recent)');
like($lines[1], qr/^ats,Co,3,/, 'kept row id 3 (recent)');
unlike($out, qr/^ats,Co,2,/m, 'dropped row id 2 (old)');

done_testing;
