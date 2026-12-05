#!/bin/perl -w

use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/lib";

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;
use Text::Unidecode qw(unidecode);
use LocationSlugParser;

binmode(STDIN,  ':encoding(UTF-8)');
binmode(STDOUT, ':encoding(UTF-8)');

while (my $line = <STDIN>) {
    my $ok = eval {
    	$line =~ s/\r?\n\z//;
		$line = norm($line // '');
		print "$line\n" unless $line eq '';
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        next;
    }
}

sub norm {
	my ($line) = @_;
	return '' if !defined $line || $line eq "";
	$line = lc(unidecode($line));
    $line =~ s/[^a-z:{}[],"'\s]/ /g;
    $line =~ s/\s+$//g;
    $line =~ s/\s+/ /g;
	return $line;
}
