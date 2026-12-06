#!/usr/bin/perl -w
use strict;
use warnings;
use utf8;
use JSON::PP qw(decode_json);

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

my ($depfile, $department);
while (@ARGV) {
    my $arg = shift;
    $depfile    = shift if $arg =~ /^-dep$/;
    $department = shift if $arg =~ /^-g$/;
}
die "Usage: validate-dep.pl -dep FILE -g DEPARTMENT\n"
    unless defined $depfile && defined $department;

open my $fh, '<:encoding(UTF-8)', $depfile
    or do { print STDERR "error: cannot open $depfile: $!\n"; exit 2 };
local $/;
my $data = eval { decode_json(<$fh>) };
close $fh;
if ($@ || ref($data) ne 'HASH') {
    print STDERR "error: $depfile is not a JSON object\n";
    exit 2;
}

my $want = norm($department);
for my $k (keys %$data) {
    exit 0 if norm($k) eq $want;
}

print STDERR "error: --dep '$department' (slug '$want') not found in $depfile\n";
print STDERR "available groups:\n";
print STDERR "  - $_\n" for sort keys %$data;
exit 1;

sub norm {
    my $s = shift // '';
    $s = lc $s;
    $s =~ s/[^a-z\s]/ /g;
    $s =~ s/^\s+|\s+$//g;
    $s =~ s/\s+/-/g;
    return $s;
}
