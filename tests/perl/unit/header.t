#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use DateTime;

my $dir   = tempdir(CLEANUP => 1);
my $stamp = DateTime->now(time_zone => 'UTC')
    ->subtract(days => 10)->strftime('%Y-%m-%dT%H:%M:%S+00:00');

my $header = "ats,company,id,title,department,team,employmentType,location,isRemote,workplaceType,publishedAt,jobUrl,matched\n";
my $data   = "ats,Acme,1,Eng,Engineering,Backend,ft,Berlin,false,onsite,$stamp,http://x,1\n";

sub run_with {
    my ($content, $args) = @_;
    my $infile = "$dir/in.csv";
    open my $fh, '>', $infile or die; print $fh $content; close $fh;
    my $out = qx{perl src/perl/filter-time.pl $args < $infile 2>/dev/null};
    return ($? >> 8, $out);
}

# Case 1: -h + header -> line 1 dropped, data kept.
{
    my ($rc, $out) = run_with($header . $data, '-c 11 -d 180 -h');
    is($rc, 0, 'header + -h: exits 0');
    my @lines = grep { /\S/ } split /\n/, $out;
    is(scalar @lines, 1, 'header + -h: one line out');
    like($lines[0], qr/^ats,Acme,1,/, 'header + -h: data row survived, header dropped');
}

# Case 2: no -h + header -> eval fallback passes header through unchanged.
{
    my ($rc, $out) = run_with($header . $data, '-c 11 -d 180');
    is($rc, 0, 'header no -h: exits 0');
    like($out, qr/^ats,company,id/m, 'header no -h: header passes through');
    my @lines = grep { /\S/ } split /\n/, $out;
    is(scalar @lines, 2, 'header no -h: both lines out');
}

# Case 3: no -h + no header -> first data row is not dropped.
{
    my ($rc, $out) = run_with($data, '-c 11 -d 180');
    is($rc, 0, 'no header no -h: exits 0');
    my @lines = grep { /\S/ } split /\n/, $out;
    is(scalar @lines, 1, 'no header no -h: one line out');
    like($lines[0], qr/^ats,Acme,1,/, 'no header no -h: data preserved');
}

done_testing;
