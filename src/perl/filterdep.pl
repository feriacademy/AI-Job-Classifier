#!/bin/perl -w

use strict;
use warnings;

use JSON::PP qw(encode_json decode_json);
use Data::Dumper;
use Text::CSV_XS;

my ($file, $filter);
my ($json, $col);

while (@ARGV) {
    my $arg = shift;
    $file   = shift if $arg =~ /^-dep$/;
    $filter   = shift if $arg =~ /^-g$/;
	$col	=  shift if $arg =~ /^-c$/;
}

{
	open my $fh, "<:encoding(UTF-8)", $file or die "Cannot open $file: $!";
	local $/;
	$json = <$fh>;
	close $fh;
}

my $data = decode_json($json);  # hash reference if the JSON root is an object

my %Group = ();

for my $key (keys %$data) {
	for my $mem (@{$$data{$key}}) {
		$Group{$mem} = $key;
	}
}

#print Dumper \%Group;

my $csv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });

$filter = norm ($filter);
undef $filter if ($filter eq ""); 

while (my $line = <STDIN>) {
    chomp $line;
    $csv->parse($line) or die "Invalid CSV line: $line";
	my @list = $csv->fields;
	my $str = norm($list[$col]);

    if (defined $filter && exists $Group{$str} && norm($Group{$str}) eq $filter) {
        print "$line\n"
    }
	elsif (! defined $filter && ! exists $Group{$str}) {
        print "$line\n"
	}
}

sub norm {
	my ($str) = @_;
    $str = lc $str;                       # normalize FIRST
    $str =~ s/[^a-z\s]/ /g;
    $str =~ s/\s+/ /g;
    $str =~ s/^\s+|\s+$//g;
	return $str;
}

