#!/bin/perl -w

use strict;
use warnings;
use utf8;
use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;
use Text::Unidecode qw(unidecode);

binmode(STDIN,  ':encoding(UTF-8)');
binmode(STDOUT, ':encoding(UTF-8)');

# Header reference (columns; 1-based; Perl scripts convert to 0-based):
#   1:ats 2:company 3:id 4:title 5:department 6:team 7:employmentType
#   8:location 9:isRemote 10:workplaceType 11:publishedAt 12:jobUrl 13:matched
# ---------------------------------------------------------------------------

my $col;

while (@ARGV) {
    my $arg = shift;
    $col   = shift if $arg =~ /^-c$/;
}
$col--; # perl list start from zero

my $csv    = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my %group_count   = ();   # canonical group -> count

while (my $line = <STDIN>) {
    my $ok = eval {
    	$line =~ s/\r?\n\z//;
		next if $line eq '';

		$csv->parse($line) or die "Invalid CSV: $line\n";
		my @list = $csv->fields;
		$group_count{norm($list[$col])}++;

        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        next;
    }
}

#print Dumper \%group_count;

# 1) All canonical groups (even with 0 hits), sorted by count desc then name
print "=== GROUP totals ===\n";
my @sortGroup = sort { $group_count{$b} <=> $group_count{$a} } keys %group_count;
for my $g ( @sortGroup) {
    printf "%-40s %d\n", $g, ($group_count{$g} // 0);
}

=pod
# 2) Unmatched raw values, sorted by count desc
print "\n=== Unmatched raw values ===\n";
my @sorted = sort { $unknown_count{$b} <=> $unknown_count{$a} } keys %unknown_count;
for my $u (@sorted) {
	last if($unknown_count{$u}<30);
    printf "%-40s %d\n", $u, $unknown_count{$u};
}
=cut

sub norm {
	my ($line) = @_;
	$line = lc(unidecode($line));
    $line =~ s/[^a-z]/ /g;
    $line =~ s/^\s+|\s+$//g;
    $line =~ s/\s+/-/g;
	return $line;
}

