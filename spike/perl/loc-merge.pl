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
my @files = @ARGV;

my $loc = {};
for my $f (@files) {
	next unless readable_file($f);

    my $ok = eval {
		my $hash = read_json($f);
		#print Dumper $hash;
		$loc = deep_union($loc, $hash);
        1;
    };
    if (!$ok) {
        print STDERR "Error processing file: $@";
        next;
    }
}

#print STDERR Dumper $loc;
#print encode_json($loc);

print JSON::PP->new->pretty->canonical->encode($loc);

=pod
# 1) All canonical groups (even with 0 hits), sorted by count desc then name
print "=== GROUP totals ===\n";
my @sortGroup = sort { $group_count{$b} <=> $group_count{$a} } keys %group_count;
for my $g ( @sortGroup) {
    printf "%-40s %d\n", $g, ($group_count{$g} // 0);
}


# 2) Unmatched raw values, sorted by count desc
print "\n=== Unmatched raw values ===\n";
my @sorted = sort { $unknown_count{$b} <=> $unknown_count{$a} } keys %unknown_count;
for my $u (@sorted) {
	last if($unknown_count{$u}<30);
    printf "%-40s %d\n", $u, $unknown_count{$u};
}
=cut

sub readable_file {
    my ($p) = @_;
    return (defined $p && (!ref $p) && (length $p) && ( -f $p) && ( -r $p))?1:0;
}

# Canonical key for dedupe: stable JSON encoding of any (nested) value.
sub _key {
    my $v = shift;
    return JSON::PP->new->canonical->allow_nonref->encode($v);
}

sub _uniq {
    my @in = @_;
    my %seen;
    return [ grep { !$seen{ _key($_) }++ } @in ];
}

sub _uniq2 {
    my @in = @_;
    my %seen;
    my @out;
    for my $v (@in) {
        next if $seen{ _key($v) }++;
        push @out, $v;
    }
    return \@out;
}

sub deep_union {
    my ($a, $b) = @_;

    # both hashes -> recurse per key, union of keys
    if (ref $a eq 'HASH' && ref $b eq 'HASH') {
        my %out = %$a;
        for my $k (keys %$b) {
            $out{$k} = exists $out{$k} ? deep_union($out{$k}, $b->{$k}) : $b->{$k};
        }
        return \%out;
    }

    # both arrays -> concatenate then dedupe (keep first occurrence)
    if (ref $a eq 'ARRAY' && ref $b eq 'ARRAY') {
        return _uniq(@$a, @$b);
    }

    # one side array, other scalar/hash -> append, dedupe
    if (ref $a eq 'ARRAY') { return _uniq(@$a, $b) }
    if (ref $b eq 'ARRAY') { return _uniq($a, @$b) }

    # both scalars (or one undef) -> promote to array, dedupe
    # if identical scalars, dedupe collapses to a single-element array
    my $merged = _uniq($a, $b);
    return @$merged == 1 ? $merged->[0] : $merged;   # keep scalar if no collision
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

