#!/bin/perl -w

use strict;
use warnings;

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;

use DateTime;
use DateTime::Format::ISO8601;

my ($days, $col);

while (@ARGV) {
    my $arg = shift;
    $days   = shift if $arg =~ /^-d$/;
	$col	=  shift if $arg =~ /^-c$/;
}

my $csv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $cutoff = DateTime->now(time_zone => "UTC")->subtract(days => $days);

while (my $line = <STDIN>) {
    $line =~ s/\r?\n\z//;
    if(! $csv->parse($line)){
		print STDERR "Invalid CSV: $line\n";
		next;
	}
	my @list = $csv->fields;
	my $str = $list[$col];

	my $time = eval { DateTime::Format::ISO8601->parse_datetime($str) };
	if ($@) {
		print STDERR "Invalid time: $line\n";
		next;
	}

	if (DateTime->compare($time, $cutoff) > 0) {
		print "$line\n";
	}
}


