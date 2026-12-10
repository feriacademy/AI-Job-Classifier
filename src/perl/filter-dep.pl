#!/bin/perl -w

use strict;
use warnings;
use utf8;

use JSON::PP;
use Data::Dumper;
use Text::CSV_XS;

use FindBin;
use lib "$FindBin::Bin/lib";
use TextNormalizer;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

my ($file, $filter, $col);

while (@ARGV) {
    my $arg = shift;
    $file   = shift if $arg =~ /^-dep$/;
    $filter = shift if $arg =~ /^-g$/;
    $col    = shift if $arg =~ /^-c$/;
}
$col = $col - 1 if defined $col; # convert 1-based CLI arg to 0-based Perl index
my $json = JSON::PP->new->utf8;

my $fileContent;
{
	open my $fh, "<:encoding(UTF-8)", $file or die "Cannot open $file: $!";
	local $/;
	$fileContent = <$fh>;
	close $fh;
}

my $data = json_decode($fileContent);  # hash reference if the JSON root is an object

my %Group = ();
# Keys AND values normalized at load; caller's $filter is normalized too (see line ~42).
for my $key (keys %$data) {
    my $gslug = slugify($key);
	for my $mem (@{$$data{$key}}) {
		$Group{slugify($mem)} = $gslug;
	}
	$Group{$gslug} = $gslug;
}

#print Dumper \%Group;

my $csv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });

$filter = slugify ($filter // "");
undef $filter if ($filter eq ""); 

while (my $line = <STDIN>) {
    my $ok = eval {
        my $output = process_line($line, $csv, $col, $filter, \%Group);
	    print $output if defined $output;
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        eval { print $line; 1 } or print STDERR "Failed to pass-through line: $!\n";
        next;
    }

}

# Returns output line (with trailing newline) if row matches filter, empty string otherwise.
sub process_line {
    my ($line, $csv, $col, $filter, $Group) = @_;
    my $clean = $line;
    chomp $clean;

    $csv->parse($clean) or die "Invalid CSV line: $clean";
    my @list = $csv->fields;
    my $str = slugify($list[$col] // '' );
	#print STDERR Dumper "dep: $str";
    if (defined $filter && exists $Group->{$str} && $Group->{$str} eq $filter) {
        return "$clean\n";
    }
    elsif (! defined $filter && ! exists $Group->{$str}) {
        return "$clean\n";
    }
    return undef;
}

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
