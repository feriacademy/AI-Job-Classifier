use strict;
use warnings;
use utf8;

use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../src/perl/lib";
use LocationSlugParser;

my $data = {
    georgia => {
        slugs => [qw(georgia ge)],
    },
    'united-states' => {
        slugs => [qw(united-states usa us)],
        georgia => { slugs => [qw(georgia us-ga)] },
        illinois => {
            slugs => [qw(illinois il)],
            springfield => { slugs => [qw(springfield)] },
        },
        massachusetts => {
            slugs => [qw(massachusetts ma)],
            springfield => { slugs => [qw(springfield)] },
        },
        california => {
            slugs => [qw(california)],
            'san-jose' => { slugs => [qw(san-jose-ca)] },
        },
    },
    'costa-rica' => {
        slugs => [qw(costa-rica cr)],
        'san-jose' => { slugs => [qw(san-jose)] },
    },
    germany => {
        slugs => [qw(germany deutschland)],
        berlin => { slugs => [qw(berlin)] },
        hamburg => { slugs => [qw(hamburg)] },
        hesse => {
            slugs => [qw(hesse)],
            'frankfurt-am-main' => { slugs => [qw(frankfurt-am-main frankfurt)] },
        },
        bavaria => {
            slugs => [qw(bavaria)],
            munich => { slugs => [qw(munchen)] },
        },
        'baden-wurttemberg' => {
            slugs => [qw(baden-wurttemberg)],
            stuttgart => { slugs => [qw(stuttgart)] },
        },
        'north-rhine-westphalia' => {
            slugs => [qw(north-rhine-westphalia)],
            cologne => { slugs => [qw(koln)] },
        },
    },
    france => {
        slugs => [qw(france)],
        paris => { slugs => [qw(paris)] },
    },
    vietnam => {
        slugs => [qw(vietnam)],
        hanoi => { slugs => [qw(hanoi hanoi-or-ho-chi-minh-city)] },
        'ho-chi-minh-city' => {
            slugs => [qw(ho-chi-minh-city hanoi-or-ho-chi-minh-city)],
        },
    },
};

my $parser = LocationSlugParser->new(
    data   => $data,
    levels => { 1 => 'country', 2 => 'state', 3 => 'city' },
);

sub only_location {
    my ($result, $description) = @_;
    is(scalar @{ $result->{locations} }, 1, "$description: exactly one location");
    is(scalar @{ $result->{equivocals} }, 0, "$description: no equivocal group");
    return $result->{locations}[0];
}

# Country names are context for a place, not additional place results.
my $frankfurt_suffix = $parser->parse('frankfurt-am-main-germany');
my $frankfurt1 = only_location($frankfurt_suffix, 'full place name with country suffix');
is($frankfurt1->{country}, 'germany', 'country suffix is included in the resolved place');
is($frankfurt1->{state}, 'hesse', 'state path is retained');
is($frankfurt1->{city}, 'frankfurt-am-main', 'city path is retained');
is($frankfurt1->{'matched-slug'}, 'frankfurt-am-main-germany', 'composite alias is reported');

my $frankfurt_prefix = $parser->parse('germany-frankfurt-am-main');
my $frankfurt2 = only_location($frankfurt_prefix, 'full place name with country prefix');
is($frankfurt2->{city}, 'frankfurt-am-main', 'country prefix resolves the same place');

my $frankfurt_short = $parser->parse('frankfurt-germany');
my $frankfurt3 = only_location($frankfurt_short, 'short place alias with country');
is($frankfurt3->{city}, 'frankfurt-am-main', 'short city alias maps to its canonical place');

# A concatenated list of places must remain separate places, not one partial
# composite or fragments of the same place.
my $multi = $parser->parse(
    'berlin-frankfurt-am-main-hamburg-koln-munchen-stuttgart'
);
is($multi->{status}, 'resolved', 'concatenated list resolves completely');
is(scalar @{ $multi->{locations} }, 6, 'all six places are returned');
is_deeply(
    [ map { $_->{city} // $_->{state} } @{ $multi->{locations} } ],
    [
        'berlin',
        'frankfurt-am-main',
        'hamburg',
        'cologne',
        'munich',
        'stuttgart',
    ],
    'longest area matches preserve complete place names and input order',
);

# A single country anchor can qualify multiple places in the same string.
my $multi_with_country = $parser->parse(
    'berlin-frankfurt-am-main-hamburg-germany'
);
is($multi_with_country->{status}, 'resolved', 'multiple places plus country resolve');
is(scalar @{ $multi_with_country->{locations} }, 3, 'country is not emitted as a fourth location');
is_deeply(
    [ map { $_->{country} } @{ $multi_with_country->{locations} } ],
    [qw(germany germany germany)],
    'country context is attached to each place',
);

# Multiple country anchors disambiguate their closest location groups.
my $country_pairs = $parser->parse('berlin-germany-paris-france');
is($country_pairs->{status}, 'resolved', 'two country/place pairs resolve');
is(scalar @{ $country_pairs->{locations} }, 2, 'country anchors are not duplicate locations');
is_deeply(
    [ map { $_->{city} // $_->{state} } @{ $country_pairs->{locations} } ],
    [qw(berlin paris)],
    'each place is associated with its nearby country',
);

# A parent state is redundant when a more specific child place is present.
my $parent_and_city = $parser->parse('hesse-frankfurt-am-main');
is($parent_and_city->{status}, 'resolved', 'redundant parent token is still counted as recognised');
my $frankfurt4 = only_location($parent_and_city, 'state plus its city');
is($frankfurt4->{city}, 'frankfurt-am-main', 'the child city is retained');

# Same text can name a country or an area. Keep all candidates together.
my $georgia = $parser->parse('georgia');
is($georgia->{status}, 'resolved', 'ambiguity alone does not make parse partial');
is(scalar @{ $georgia->{locations} }, 0, 'ambiguous candidates are not flattened');
is(scalar @{ $georgia->{equivocals} }, 1, 'one equivocal group is returned');
is(scalar @{ $georgia->{equivocals}[0] }, 2, 'both Georgia candidates are retained');
is_deeply(
    [ sort map { $_->{country} } @{ $georgia->{equivocals}[0] } ],
    [qw(georgia united-states)],
    'country and state interpretations are preserved',
);

my $georgia_us = $parser->parse('georgia-usa');
my $georgia_state = only_location($georgia_us, 'country-qualified ambiguous area');
is($georgia_state->{country}, 'united-states', 'USA disambiguates Georgia as the US state');
is($georgia_state->{state}, 'georgia', 'the state path is returned');

my $georgia_us_with_extra = $parser->parse('georgia-usa-remote');
my $georgia_state2 = only_location($georgia_us_with_extra, 'country-qualified area with ignored qualifier');
is($georgia_state2->{country}, 'united-states', 'the same-span country candidate is suppressed after disambiguation');

# A state name or abbreviation disambiguates a city shared by several states.
my $springfield_ambiguous = $parser->parse('springfield');
is(scalar @{ $springfield_ambiguous->{equivocals} }, 1, 'Springfield without state remains ambiguous');
is(scalar @{ $springfield_ambiguous->{equivocals}[0] }, 2, 'both Springfield candidates are retained');
my $springfield_il = $parser->parse('springfield-il');
is($springfield_il->{status}, 'resolved', 'the state token remains recognised after its redundant row is removed');
my $springfield_location = only_location($springfield_il, 'Springfield with state abbreviation');
is($springfield_location->{country}, 'united-states', 'state context retains country');
is($springfield_location->{state}, 'illinois', 'state abbreviation selects Illinois');
is($springfield_location->{city}, 'springfield', 'state is combined with the city result');

# Exact aliases should beat shorter aliases and never use substring matching.
my $san_jose_cr = $parser->parse('san-jose');
my $san_jose_only = only_location($san_jose_cr, 'short San Jose alias');
is($san_jose_only->{country}, 'costa-rica', 'short slug matches only its explicit dictionary mapping');

my $san_jose_ca = $parser->parse('san-jose-ca');
my $san_jose = only_location($san_jose_ca, 'explicit longer San Jose slug');
is($san_jose->{country}, 'united-states', 'long alias resolves to its exact country');
is($san_jose->{state}, 'california', 'long alias resolves to its exact state');

# The original country-qualified area aliases remain supported in both orders.
my $uae_parser = LocationSlugParser->new(
    data => {
        'united-arab-emirates' => {
            slugs => [qw(united-arab-emirates uae emirate)],
            dubai => {
                slugs => ['dubai'],
                dubai => { slugs => [qw(dubai dubai-dubai)] },
            },
            'abu-dhabi' => { slugs => ['abu-dhabi'] },
        },
    },
);
for my $qualified_slug (
    'dubai-dubai-united-arab-emirates',
    'dubai-uae',
    'uae-abu-dhabi',
    'abu-dhabi-united-arab-emirates',
) {
    my $qualified = $uae_parser->parse($qualified_slug);
    is(scalar @{ $qualified->{locations} }, 1, "$qualified_slug resolves as one location");
    is(scalar @{ $qualified->{equivocals} }, 0, "$qualified_slug has no duplicate country/area group");
}

# A dictionary slug may intentionally represent an OR-alternative group.
my $hanoi_or_hcm = $parser->parse('hanoi-or-ho-chi-minh-city');
is(scalar @{ $hanoi_or_hcm->{equivocals} }, 1, 'OR slug remains one ambiguous group');
is(scalar @{ $hanoi_or_hcm->{equivocals}[0] }, 2, 'both city candidates are retained');

# Arbitrary hierarchy depths remain supported.
my $deep_parser = LocationSlugParser->new(
    data => {
        germany => {
            slugs => ['germany'],
            bavaria => {
                slugs => ['bavaria'],
                'upper-bavaria' => {
                    slugs => ['upper-bavaria'],
                    munich => {
                        slugs => ['munich'],
                        schwabing => { slugs => ['schwabing'] },
                    },
                },
            },
        },
    },
    levels => { 1 => 'country', 2 => 'state', 4 => 'city' },
);

my $munich = $deep_parser->parse('munich')->{locations}[0];
is($munich->{country}, 'germany', 'deep hierarchy country is retained');
is($munich->{state}, 'bavaria', 'deep hierarchy state is retained');
is($munich->{'level-3'}, 'upper-bavaria', 'unnamed depth gets a level-N field');
is($munich->{city}, 'munich', 'configured city depth is used');
is($deep_parser->parse('schwabing')->{locations}[0]{'level-5'}, 'schwabing', 'deeper unnamed level is retained');

# The most specific path wins when a dictionary repeats a name at parent and child levels.
my $repeated_name_parser = LocationSlugParser->new(
    data => {
        'united-arab-emirates' => {
            slugs => ['united-arab-emirates'],
            dubai => {
                slugs => ['dubai'],
                dubai => { slugs => [qw(dubai dubai-dubai)] },
            },
        },
    },
);
my $dubai_result = $repeated_name_parser->parse('dubai');
is(scalar @{ $dubai_result->{locations} }, 1, 'repeated hierarchy name produces one location');
is(scalar @{ $dubai_result->{equivocals} }, 0, 'parent/child repetition is not treated as ambiguity');
is($dubai_result->{locations}[0]{'level-3'}, 'dubai', 'the most specific repeated-name path is retained');

# Status and ignored workplace terms.
is($parser->parse('munchen-unknown')->{status}, 'partial', 'known plus unknown is partial');
is($parser->parse('unknown')->{status}, 'unresolved', 'unknown-only input is unresolved');
is($parser->parse('remote-germany')->{status}, 'resolved', 'remote is ignored as a workplace qualifier');
is($parser->parse('')->{status}, 'empty', 'empty input is empty');

# Canonical JSON keys are returned, but are not independently searchable.
my $keys_only = LocationSlugParser->new(
    data => { norland => { slugs => ['nld'], city => { slugs => ['city-alias'] } } },
);
is($keys_only->parse('norland')->{status}, 'unresolved', 'JSON key without an explicit slug is not indexed');
is($keys_only->parse('city')->{status}, 'unresolved', 'child key without an explicit slug is not indexed');

# Accents are normalised consistently between input and dictionary aliases.
my $accent_parser = LocationSlugParser->new(
    data => { germany => { slugs => ['germany'], munich => { slugs => ['munchen'] } } },
);
is($accent_parser->parse('München')->{locations}[0]{state}, 'munich', 'accented input normalises to slug');


# Longest-match regression cases: each composite alias consumes all of its
# tokens, so a suffix cannot be reused as a separate country alias.
my $sequence_parser = LocationSlugParser->new(
    data => {
        canada => { slugs => [qw(canada ca)] },
        montserrat => { slugs => [qw(montserrat ms)] },
        tunisia => { slugs => [qw(tunisia tn)] },
        'united-states' => {
            slugs => [qw(united-states usa us)],
            california => {
                slugs => [qw(california ca)],
                'san-francisco' => { slugs => ['san-francisco'] },
            },
            'new-york' => {
                slugs => [qw(new-york ny)],
                'new-york-city' => { slugs => ['new-york-city'] },
            },
            mississippi => {
                slugs => [qw(mississippi ms)],
                southaven => { slugs => ['southaven'] },
            },
            tennessee => {
                slugs => [qw(tennessee tn)],
                memphis => { slugs => ['memphis'] },
            },
        },
    },
    levels => { 1 => 'country', 2 => 'state', 3 => 'city' },
);

my $sf_nyc = $sequence_parser->parse(
    'san-francisco-ca-new-york-city-ny'
);
is($sf_nyc->{status}, 'resolved', 'two longest city/state sequences resolve');
is(scalar @{ $sf_nyc->{locations} }, 2, 'consumed state abbreviations are not reused as countries');
is_deeply(
    [ map { $_->{'matched-slug'} } @{ $sf_nyc->{locations} } ],
    [ 'san-francisco-ca', 'new-york-city-ny' ],
    'each result reports the complete matched sequence',
);
is_deeply(
    [ map { $_->{state} } @{ $sf_nyc->{locations} } ],
    [ 'california', 'new-york' ],
    'the complete sequences resolve to their correct states',
);
ok(
    !(grep { $_->{country} eq 'canada' } @{ $sf_nyc->{locations} }),
    'the CA suffix is not reused as Canada',
);

my $huntington = $sequence_parser->parse(
    'huntington-beach-california-united-states'
);
is($huntington->{status}, 'partial', 'unmatched city words remain partial');
is_deeply(
    $huntington->{unresolved}, [qw(huntington beach)],
    'only the unmatched city words remain unresolved',
);
is(scalar @{ $huntington->{locations} }, 1, 'state and country form one match');
is(
    $huntington->{locations}[0]{'matched-slug'},
    'california-united-states',
    'state-country sequence is reported as the complete matched slug',
);
is($huntington->{locations}[0]{state}, 'california', 'state-country sequence resolves California');

my $southaven_memphis = $sequence_parser->parse('southaven-ms-memphis-tn');
is($southaven_memphis->{status}, 'resolved', 'both city/state sequences resolve');
is(scalar @{ $southaven_memphis->{locations} }, 2, 'state abbreviations are not reused as countries');
is_deeply(
    [ map { $_->{'matched-slug'} } @{ $southaven_memphis->{locations} } ],
    [ 'southaven-ms', 'memphis-tn' ],
    'both city/state sequences are consumed exactly once',
);
ok(
    !(grep { $_->{country} eq 'montserrat' || $_->{country} eq 'tunisia' }
        @{ $southaven_memphis->{locations} }),
    'MS and TN are not emitted as separate country matches',
);

# Tries start at every hierarchy level, not only at the country root.
my $deep_sequences = LocationSlugParser->new(
    data => {
        germany => {
            slugs => ['germany'],
            bavaria => {
                slugs => ['bavaria'],
                'upper-bavaria' => {
                    slugs => ['upper-bavaria'],
                    munich => { slugs => ['munich'] },
                },
            },
        },
    },
    levels => { 1 => 'country', 2 => 'state', 4 => 'city' },
);
for my $phrase (
    'bavaria-upper-bavaria-munich',
    'munich-upper-bavaria-bavaria',
) {
    my $result = $deep_sequences->parse($phrase);
    is(scalar @{ $result->{locations} }, 1, "$phrase matches from an interior hierarchy level");
    is(
        $result->{locations}[0]{'matched-slug'},
        $phrase,
        "$phrase is retained as the complete match",
    );
    is($result->{locations}[0]{city}, 'munich', 'the deepest hierarchy node is returned');
}

# A. Repeated or synonymous aliases of the same place resolve exactly once.
my $synonym_parser = LocationSlugParser->new(
    data => {
        'united-states' => { slugs => [qw(united-states usa us)] },
        germany         => { slugs => [qw(germany deutschland)] },
        singapore       => {
            slugs     => ['singapore'],
            singapore => { slugs => ['singapore'] },
        },
    },
);
for my $case (
    [ 'usa-us'                       => 'united-states' ],
    [ 'united-states-usa-us'         => 'united-states' ],
    [ 'germany-deutschland'          => 'germany'       ],
    [ 'singapore-singapore-singapore' => 'singapore'    ],
) {
    my ($input, $country) = @$case;
    my $result = $synonym_parser->parse($input);
    is($result->{status}, 'resolved', "$input is resolved");
    is(scalar @{ $result->{locations} }, 1, "$input yields exactly one location");
    is(scalar @{ $result->{equivocals} }, 0, "$input yields no equivocal group");
    is($result->{locations}[0]{country}, $country, "$input resolves to $country");
}

# B. Different aliases of one place are de-duplicated on the record path.
for my $input ('munchen-munchen', 'munchen-munich', 'munich-munchen-germany') {
    my $dedup_parser = LocationSlugParser->new(
        data => { germany => {
            slugs  => ['germany'],
            munich => { slugs => [qw(munchen munich)] },
        } },
    );
    my $result = $dedup_parser->parse($input);
    is(scalar @{ $result->{locations} }, 1, "$input reports the place once");
    is($result->{locations}[0]{state}, 'munich', "$input resolves to munich");
}

# C. Any ordered subset of a path's ancestors may be omitted.
my $gap_parser = LocationSlugParser->new(
    data => {
        germany => {
            slugs => ['germany'],
            bavaria => {
                slugs => ['bavaria'],
                'upper-bavaria' => {
                    slugs => ['upper-bavaria'],
                    munich => {
                        slugs     => ['munich'],
                        schwabing => { slugs => ['schwabing'] },
                    },
                },
            },
        },
    },
    levels => { 1 => 'country', 2 => 'state', 3 => 'district',
                4 => 'city',    5 => 'quarter' },
);
for my $case (
    [ 'germany-bavaria-upper-bavaria-munich-schwabing' => 'quarter'  ],
    [ 'germany-bavaria-upper-bavaria-munich'           => 'city'     ],
    [ 'germany-bavaria-upper-bavaria'                  => 'district' ],
    [ 'bavaria-upper-bavaria-munich-schwabing'         => 'quarter'  ],
    [ 'upper-bavaria-munich-schwabing'                 => 'quarter'  ],
    [ 'germany-bavaria-munich-schwabing'               => 'quarter'  ],
    [ 'germany-munich-schwabing'                       => 'quarter'  ],
    [ 'germany-bavaria-schwabing'                      => 'quarter'  ],
    [ 'germany-upper-bavaria-munich-schwabing'         => 'quarter'  ],
    [ 'germany-upper-bavaria-schwabing'                => 'quarter'  ],
    [ 'bavaria-schwabing'                              => 'quarter'  ],
    [ 'upper-bavaria-schwabing'                        => 'quarter'  ],
    [ 'schwabing-munich-germany'                       => 'quarter'  ],
    [ 'schwabing-bavaria'                              => 'quarter'  ],
) {
    my ($input, $deepest) = @$case;
    my $result = $gap_parser->parse($input);
    is($result->{status}, 'resolved', "$input is resolved");
    is(scalar @{ $result->{locations} }, 1, "$input yields one path");
    is(scalar @{ $result->{equivocals} }, 0, "$input is not ambiguous");
    is($result->{locations}[0]{'matched-slug'}, $input, "$input is consumed completely");
    my @fields = qw(country state district city quarter);
    my ($last) = grep { exists $result->{locations}[0]{$_} } reverse @fields;
    is($last, $deepest, "$input ends at the $deepest level");
}

done_testing;
