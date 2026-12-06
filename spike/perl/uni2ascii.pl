#!/bin/perl -w

use strict;
use warnings;
use utf8;

use Data::Dumper;
use Text::Unidecode qw(unidecode);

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
	$line = lc(unidecode($line));
	return $line;
}
