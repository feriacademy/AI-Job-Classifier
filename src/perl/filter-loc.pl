#!/bin/perl -w

use strict;
use warnings;
use utf8;

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

my ($match, $col);

while (@ARGV) {
    my $arg = shift;
    $match   = shift if $arg =~ /^-m$/;
    $col    = shift if $arg =~ /^-c$/;
}
die "Usage: filter-loc.pl -m <regex> -c <col>\n" unless defined $match && defined $col;

$col = $col - 1 if defined $col; # convert 1-based CLI arg to 0-based Perl index

my $csv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });

while (my $line = <STDIN>) {
    my $ok = eval {
        my $output = process_line($line, $csv, $col, $match);
	    print $output if defined $output;
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        eval { print $line; 1 } or print STDERR "Failed to pass-through line: $!\n";
        next;
    }
}

# Returns output line (with trailing newline) if row is recent, empty string otherwise.
sub process_line {
    my ($line, $csv, $col, $match) = @_;
    my $clean = $line;
    $clean =~ s/\r?\n\z//;

    $csv->parse($clean) or die "Invalid CSV: $clean\n";

    my @list = $csv->fields;
    my $str = norm ($list[$col] // '');

	#print STDERR Dumper "loc: $str";

	if ($str eq '' || $str =~ m/$match/i) {
		return "$clean\n";
	}

    return undef;
}

sub norm {
	my ($str) = @_;
    $str = lc $str;
    $str =~ s/[^a-z\s]/ /g;
    $str =~ s/^\s+|\s+$//g;
    $str =~ s/\s+/-/g;
	return $str;
}

