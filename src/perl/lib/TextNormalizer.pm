package TextNormalizer;
use strict;
use warnings;
use utf8;
use Text::Unidecode qw(unidecode);

use Exporter 'import';

our @EXPORT    = qw(slugify normalize);
our @EXPORT_OK = qw(stripSlugify);

sub normalize {
    my ($text) = @_;
    return '' if !defined $text || $text eq "";
    $text = lc(unidecode($text));
    $text =~ s/[^a-zA-Z0-9]/ /g;
    $text =~ s/^\s+|\s+$//g;
    $text =~ s/\s+/ /g;
    return $text;
}

sub slugify {
    my ($text) = @_;
    return '' if !defined $text || $text eq "";
    $text = lc(unidecode($text));
    $text =~ s/[^a-z]/ /g;
    $text =~ s/^\s+|\s+$//g;
    $text =~ s/\s+/-/g;
    return $text;
}

sub stripSlugify {
    my ($text, $rmrgx) = @_;
    return '' if !defined $text || $text eq "";

    $text = lc(unidecode($text));
    $text =~ s/\b(?:$rmrgx)\b//gi if (defined $rmrgx && $rmrgx ne "");
    $text =~ s/[^a-z]/ /g;
    $text =~ s/^\s+|\s+$//g;
    $text =~ s/\s+/-/g;
    return $text;
}

1;
