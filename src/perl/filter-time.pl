#!/bin/perl -w

use strict;
use warnings;
use utf8;

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;

use DateTime;
use DateTime::Format::ISO8601;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

my ($days, $col, $skip_header);

while (@ARGV) {
    my $arg = shift;
    $days        = shift if $arg =~ /^-d$/;
    $col         = shift if $arg =~ /^-c$/;
    $skip_header = 1     if $arg =~ /^-h$/;
}

$col = $col - 1 if defined $col; # convert 1-based CLI arg to 0-based Perl index

my $csv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $cutoff = DateTime->now(time_zone => "UTC")->subtract(days => $days);

my $first = 1;
while (my $line = <STDIN>) {
    if ($first) {
        $first = 0;
        next if $skip_header;
    }
    my $ok = eval {
        my $output = process_line($line, $csv, $col, $cutoff);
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
    my ($line, $csv, $col, $cutoff) = @_;
    my $clean = $line;
    $clean =~ s/\r?\n\z//;

    $csv->parse($clean) or die "Invalid CSV: $clean\n";

    my @list = $csv->fields;
    my $str = $list[$col] // '';
	#print STDERR Dumper "time: $str";
    my $time = DateTime::Format::ISO8601->parse_datetime($str);

    if (DateTime->compare($time, $cutoff) > 0) {
        return "$clean\n";
    }
    return undef;
}

