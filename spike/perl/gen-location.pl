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
my $hash = read_json($file);
my $loc = slug2loc($hash);
#my $chash = clean($hash);
my $parser = LocationSlugParser->new(data => $hash);

#print JSON::PP->new->pretty->canonical->encode($chash);

my $total = 0;
my $slugs = 0;
my $random = 0;
# 1) All canonical groups (even with 0 hits), sorted by count desc then name
print "=== GROUP totals ===\n";
my @sortGroup = sort { $group_count{$b} <=> $group_count{$a} } keys %group_count;
for my $g ( @sortGroup) {
	$total += $group_count{$g};
	#next if (length($g) < 30);

	#if( exists $$loc{$g}){
	#if( $group_count{$g} > 3){ # less than 10%
	#	$slugs += $group_count{$g};
	#	next;
	#}
    #printf "$g\n";

	my $result = $parser->parse($g);
	if(!($$result{'status'} eq 'partial' || $$result{'status'} eq 'resolved') ){
    	printf "%-40s %d\n", $g, ($group_count{$g} // 0);
	}
	$random += $group_count{$g};
}

print "=== GROUP totals ===\n";
print "total: $total\n";
print "slugs: $slugs\n";
print "random: $random\n";
=pod
# 2) Unmatched raw values, sorted by count desc
print "\n=== Unmatched raw values ===\n";
my @sorted = sort { $unknown_count{$b} <=> $unknown_count{$a} } keys %unknown_count;
for my $u (@sorted) {
	last if($unknown_count{$u}<30);
    printf "%-40s %d\n", $u, $unknown_count{$u};
}
=cut

sub slug2loc {
	my ($data) = @_;
	my %result;

	for my $country (keys %$data) {
		my $c = $data->{$country};

		$c->{slugs} = exists $c->{slugs}? [@{$c->{slugs}},$country]:[$country];
		# country-level slugs
		for my $slug (@{ $c->{slugs} // [] }) {
		    $result{$slug} = { 'country' => $country };
		}

		# state-level slugs
		for my $state (grep { $_ ne 'slugs' } keys %$c) {
			$c->{$state}{slugs} = exists $c->{$state}{slugs}? [@{$c->{$state}{slugs}},$state]:[$state];
		    for my $slug (@{ $c->{$state}{slugs} // [] }) {
		        $result{$slug} = { 'country' => $country, 'state' => $state };
		    }
		}
	}
	return \%result;
}

sub clean {
	my ($data) = @_;
	my %result;

	for my $country (keys %$data) {
		my $c = $data->{$country};

		#print Dumper $c->{slugs};

		# country-level slugs
		my @clist = ();
		for my $slug (@{ $c->{slugs} // [] }) {
			my $sl = norm($slug, @words);
			next if( $sl eq '' || length $sl > $limit);
			push @clist, $sl;
		}
		$result{$country}{slugs} = _uniq(@clist, $country);
		#print Dumper $result{$country}{slugs};

		# state-level slugs
		for my $state (grep { $_ ne 'slugs' } keys %$c) {

			#print Dumper $c->{$state}{slugs};

			my @slist = ();
		    for my $slug (@{ $c->{$state}{slugs} // [] }) {
				my $sl = norm($slug, @{$result{$country}{slugs}}, @words);
				next if( $sl eq '' || length $sl > $limit);
				push @slist, $sl;
		    }
			$result{$country}{$state}{slugs} = _uniq(@slist, $state);
			#print Dumper $result{$country}{$state}{slugs};
		}
	}
	return \%result;
}

sub _uniq {
    my @in = @_;
    my %seen;
    return [ grep { !$seen{ $_ }++ } @in ];
}

sub norm {
	my ($line, @rmwords) = @_;
	return '' if !defined $line || $line eq "";
	my $rmrgx = join '|', map { quotemeta } @rmwords;
	$line = lc(unidecode($line));
	$line =~ s/\b(?:$rmrgx)\b//gi if scalar @rmwords > 0 ;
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

