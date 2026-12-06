#!/bin/perl -w

use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../../src/perl/lib";

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;
use Text::Unidecode qw(unidecode);
use LocationSlugParser;

binmode(STDIN,  ':encoding(UTF-8)');
binmode(STDOUT, ':encoding(UTF-8)');

# Header reference (columns; 1-based; Perl scripts convert to 0-based):
#   1:ats 2:company 3:id 4:title 5:department 6:team 7:employmentType
#   8:location 9:isRemote 10:workplaceType 11:publishedAt 12:jobUrl 13:matched
# ---------------------------------------------------------------------------
my $limit = 30;
my @words = ("remote","home-office","work-from-home","home-based","home","office","onsite","on-site","hybrid","days","week");

my ($col, $file);

while (@ARGV) {
    my $arg = shift;
    $col   = shift if $arg =~ /^-c$/;
    $file   = shift if $arg =~ /^-f$/;
}
$col--; # perl list start from zero
die "Usage: $0 -c <col> -f <file: wp.json> < input.csv \n" unless defined $col && defined $file;

my $csv    = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my %group_count   = ();   # canonical group -> count

while (my $line = <STDIN>) {
    my $ok = eval {
    	$line =~ s/\r?\n\z//;
		next if $line eq '';

		$csv->parse($line) or die "Invalid CSV: $line\n";
		my @list = $csv->fields;
		$group_count{norm($list[$col] // '')}++;

        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        next;
    }
}

#print Dumper \%group_count;
my $hash = read_json($file);
my $parser = LocationSlugParser->new(data => $hash);

my $total = 0;
my $resolved = 0;
my $missing = 0;

# 1) All canonical groups (even with 0 hits), sorted by count desc then name
print "=== GROUP totals ===\n";
my @sortGroup = sort { $group_count{$b} <=> $group_count{$a} } keys %group_count;
for my $g ( @sortGroup) {
	$total += $group_count{$g};

	my $result = $parser->parse($g);
	my $output;
	if($$result{'status'} eq 'partial' || $$result{'status'} eq 'resolved' ){
		$resolved += $group_count{$g};
		my @locList = ();
		for my $loc (@{$$result{'locations'}}) {
			push @locList, $$loc{'country'} . (exists $$loc{'state'}? ':' . $$loc{'state'}: '');
		}
		for my $eqvocal (@{$$result{'equivocals'}}) {
			for my $loc (@$eqvocal) {
				push @locList, $$loc{'country'} . (exists $$loc{'state'}? ':' . $$loc{'state'}: '');
			}
		}
		$output = join('|', @locList);
	}
	else {
		$missing += $group_count{$g};
   		$output = $$result{'status'};
	}

	if ($group_count{$g} > 5){
		printf("%-40s %d\n", $g, ($group_count{$g} // 0));
		print "$output\n" 
	}
}

print "=== GROUP totals ===\n";
print "total: $total\n";
print "resolved: $resolved\n";
print "missing: $missing\n";

sub _uniq {
    my @in = @_;
    my %seen;
    return [ grep { !$seen{ $_ }++ } @in ];
}

sub norm {
	my ($line) = @_;
	$line = lc(unidecode($line));
    $line =~ s/[^a-z]/ /g;
    $line =~ s/^\s+|\s+$//g;
    $line =~ s/\s+/-/g;
	return $line;
}

sub read_text {
    my ($p) = @_;
    open my $fh, '<:encoding(UTF-8)', $p or die "Cannot open $p: $!\n";
    local $/; my $t = <$fh>; close $fh;
    return $t;
}

sub read_json { decode_json(read_text($_[0])) }

