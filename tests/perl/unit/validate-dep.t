#!/usr/bin/perl
use strict; use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json);

my $dir = tempdir(CLEANUP => 1);
my $dep = "$dir/dep.json";
open my $fh, '>', $dep or die $!;
print $fh encode_json({
    'Engineering & Technology' => ['Engineering'],
    'Sales'                    => ['Sales'],
});
close $fh;

sub run {
    my ($g) = @_;
    my $err = "$dir/err.txt";
    my $out = qx{perl src/perl/validate-dep.pl -dep $dep -g '$g' 2>$err};
    my $rc  = $? >> 8;
    open my $ef, '<', $err or die; local $/; my $e = <$ef>; close $ef;
    return ($rc, $out, $e);
}

is((run('Engineering & Technology'))[0], 0, 'display name: valid');
is((run('engineering-technology'))[0],  0, 'slug: valid');
is((run('Engineering'))[0],              1, 'member name alone: not a group');
is((run('Nonsense'))[0],                 1, 'unknown: not found');
like((run('Nonsense'))[2], qr/available groups:/, 'unknown: lists groups');

done_testing;
