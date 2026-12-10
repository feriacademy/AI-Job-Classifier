#!/bin/perl -w
use strict;
use warnings;
use utf8;

use JSON::PP;
use Text::CSV_XS;
use Text::Unidecode qw(unidecode);

use FindBin;
use lib "$FindBin::Bin/lib";
use TextNormalizer qw(slugify stripSlugify);
use LocationSlugParser;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

# Header reference (columns; 1-based; Perl scripts convert to 0-based):
#   1:ats 2:company 3:id 4:title 5:department 6:team 7:employmentType
#   8:location 9:isRemote 10:workplaceType 11:publishedAt 12:jobUrl 13:matched
#   14:group 15:group_reason 16:location 17:arrangment
my @words = ("remote","home-office","work-from-home","home-based","home","office","onsite","on-site","hybrid","days","week");
my $rmrgx = join '|', map { quotemeta } @words;

my @remote = ("remote","home-office","work-from-home","home-based");
my $rergx = join '|', map { quotemeta } @remote;
my @onsite = ("onsite","office","on-site");
my $osrgx = join '|', map { quotemeta } @onsite;
my @hybrid = ("hybrid");
my $hyrgx = join '|', map { quotemeta } @hybrid;

my ($col, $file);
while (@ARGV) {
    my $arg = shift;
    $col   = shift if $arg =~ /^-c$/;
    $file   = shift if $arg =~ /^-f$/;
}
$col--; # perl list start from zero
die "Usage: filter-loc.pl -f <geo location json file> -c <col>\n" unless defined $file && defined $col;

my $csv    = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $outCsv    = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $json = JSON::PP->new->utf8;

my $hash = read_json($file);
my $parser = LocationSlugParser->new(data => $hash);

while (my $line = <STDIN>) {
    my $ok = eval {
    	$line =~ s/\r?\n\z//;
		next if $line eq '';

		$csv->parse($line) or die "Invalid CSV: $line\n";
		my @list = $csv->fields;
		my $location = parse_location($list[$col] // '');
		my $arrangment = parse_arrangment($list[$col] // '',$list[$col+1] // '',$list[$col+2] // '');
    	$outCsv->combine(@list, $location // '', $arrangment // '');
    	print $outCsv->string() . "\n";
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        next;
    }
}

sub parse_location {
	my ($locString) = @_;
	my $output;
	my $result = $parser->parse(stripSlugify($locString, $rmrgx));

	if($$result{'status'} eq 'partial' || $$result{'status'} eq 'resolved' ){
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
		$output = '';
	}
	return $output;
}

sub parse_arrangment {
	my ($location, $isRemote, $wpType) = @_;
	$location = slugify($location);
	$wpType = slugify($wpType);
	$isRemote = slugify($isRemote);

	my %list = ();
	$list{'remote'} = 1 if($location =~ s/\b(?:$rergx)\b//gi);
	$list{'onsite'} = 1 if($location =~ s/\b(?:$osrgx)\b//gi);
	$list{'hybrid'} = 1 if($location =~ s/\b(?:$hyrgx)\b//gi);

	$list{'remote'} = 1 if($wpType =~ s/\b(?:$rergx)\b//gi);
	$list{'onsite'} = 1 if($wpType =~ s/\b(?:$osrgx)\b//gi);
	$list{'hybrid'} = 1 if($wpType =~ s/\b(?:$hyrgx)\b//gi);

	#$list{'remote'} = 1 if($isRemote =~ s/\btrue\b//gi);
	$list{'onsite'} = 1 if($isRemote =~ s/\bfalse\b//gi);

	return "mixed" if( scalar keys %list > 1);
	return join('|',keys %list);
}


sub read_text {
    my ($p) = @_;
    open my $fh, '<:encoding(UTF-8)', $p or die "Cannot open $p: $!\n";
    local $/; my $t = <$fh>; close $fh;
    return $t;
}

sub read_json { json_decode(read_text($_[0])) }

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
