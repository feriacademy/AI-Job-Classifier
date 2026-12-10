#!/bin/perl -w
use strict;
use warnings;
use utf8;
use JSON::PP qw(decode_json);

use FindBin;
use lib "$FindBin::Bin/lib";
use TextNormalizer;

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

my $json = JSON::PP->new->utf8;

open my $fh, '<:encoding(UTF-8)', $depfile
    or do { print STDERR "error: cannot open $depfile: $!\n"; exit 2 };
local $/;
my $data = eval { json_decode(scalar <$fh>) };
close $fh;

if ($@ || ref($data) ne 'HASH') {
    print STDERR "error: $depfile is not a JSON object\n";
    exit 2;
}

my $want = normalize($department);
for my $k (keys %$data) {
    exit 0 if normalize($k) eq $want;
}

print STDERR "error: --dep '$department' (slug '$want') not found in $depfile\n";
print STDERR "available groups:\n";
print STDERR "  - $_\n" for sort keys %$data;
exit 1;

# JSON::PP->utf8 wants UTF-8 *bytes*. HTTP responses and :encoding(UTF-8)
# filehandles may hand us decoded character strings instead, so re-encode
# those first; feeding wide chars straight to the decoder throws
# "Wide character in subroutine entry".
sub json_decode {
    my ($text) = @_;
    return undef unless defined $text;
    utf8::encode($text) if utf8::is_utf8($text);
    return $json->decode($text);
}
