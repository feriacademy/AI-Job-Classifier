#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use JSON::PP;
use Text::Unidecode qw(unidecode);

sub slugify {
	my $s = lc(unidecode(shift // ''));
    $s =~ s/[^a-z0-9]+/-/g;
    $s =~ s/^-+|-+$//g;
    return $s;
}

my ($countries_file, $admin1_file) = @ARGV;
die "Usage: $0 countries.json admin1CodesASCII.txt\n"
    unless $countries_file && $admin1_file;

# --- Load countries ---
open my $cfh, '<:encoding(UTF-8)', $countries_file or die "Cannot open $countries_file: $!";
my $countries = JSON::PP->new->decode(do { local $/; <$cfh> })->{countries};
close $cfh;

# --- admin1: cc => [ { code_slug, name_slug } ] ---
my %states;
open my $afh, '<:encoding(UTF-8)', $admin1_file or die "Cannot open $admin1_file: $!";
while (<$afh>) {
    chomp;
    my ($code, $name, $ascii) = split /\t/;
    next unless $code =~ /^([A-Z]{2})\.(.+)$/;
    my ($cc, $sub) = ($1, $2);
    my $state_slug = slugify($ascii || $name || '');
    my $code_slug  = slugify($cc . '-' . $sub);   # e.g. "us-ca"
    push @{ $states{$cc} }, { 'state' => $state_slug, 'code' => $code_slug } if length $state_slug;
}
close $afh;

# --- Build output ---
my %output;
for my $cc (sort keys %$countries) {
    next unless $states{$cc} && @{ $states{$cc} };

    my $name = $countries->{$cc}{name};
    my $slug = slugify($name);
    next unless length $slug;

    # country slugs: name, aliases, and the country code itself
    my @country_slugs = grep { length } map { slugify($_) }
        $name, @{ $countries->{$cc}{aliases} // [] }, $cc;

    my %entry = (slugs => \@country_slugs);
    for my $s (@{ $states{$cc} }) {
        # each state: slugs = [ state name slug, state code slug ]
        $entry{ $s->{'state'} } = { slugs => [ $s->{'state'}, $s->{'code'} ] };
    }

    $output{$slug} = \%entry;
}

print JSON::PP->new->canonical->pretty->utf8->encode(\%output);
