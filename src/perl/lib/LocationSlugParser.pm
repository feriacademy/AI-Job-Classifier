package LocationSlugParser;

use strict;
use warnings;
use utf8;
use JSON::PP qw(decode_json);
use Unicode::Normalize qw(NFD);

our $VERSION = '0.1.0';

sub new {
    my ($class, %args) = @_;

    my $data = $args{data};
    if (!$data && $args{file}) {
        open my $fh, '<:encoding(UTF-8)', $args{file}
            or die "Cannot open $args{file}: $!";
        local $/;
        $data = decode_json(<$fh>);
        close $fh;
    }
    die "Pass either data => HASH or file => PATH" unless ref($data) eq 'HASH';

    my $self = bless {
        exact       => {},
        country_trie => {},
        area_trie    => {},
        area_by_alias => {},
    }, $class;

    $self->_build_indexes($data);
    return $self;
}

# Public API:
#   my $result = $parser->parse($raw_slug);
# Returns:
#   { status => resolved|partial|unresolved|empty,
#     locations => [{ country => 'germany', state => 'hesse' }, ...],
#     unresolved => ['unknown-token', ...] }
sub parse {
    my ($self, $raw) = @_;
    my $slug = _normalize($raw // '');

    return { status => 'empty', locations => [], unresolved => [] }
        unless length $slug;

    # Fast path: known complete slug. Preserve collisions as multiple candidates;
    # never let a later JSON entry overwrite an earlier one.
    if (my $known = $self->{exact}{$slug}) {
        my @countries = _unique(map { $_->{country} } @$known);
        if (@countries > 1) {
            return {
                status     => 'unresolved',
                locations  => [],
                unresolved => [$slug],
            };
        }
        return {
            status     => 'resolved',
            locations  => _dedupe_locations($known),
            unresolved => [],
        };
    }

    my @tokens = grep { length } split /-+/, $slug;
    my @anchors = $self->_country_anchors(\@tokens);

    my (@locations, @unresolved);
    my $cursor = 0;
    my $last_country;

    for my $anchor (@anchors) {
        my @segment = @tokens[$cursor .. $anchor->{start} - 1]
            if $anchor->{start} > $cursor;
        @segment = () unless @segment;

        my ($found, $unknown) = $self->_parse_area_segment(\@segment, $anchor->{country});
        push @locations, @$found;
        push @unresolved, @$unknown;

        if (defined $anchor->{country}) {
            # The country itself is explicit. If no state/city could be extracted,
            # retain country-level information rather than losing a valid country hit.
            if (!grep { $_->{country} eq $anchor->{country} } @$found) {
                push @locations, { country => $anchor->{country} };
            }
            $last_country = $anchor->{country};
        } else {
            # A country alias that identifies multiple countries is not safe to guess.
            push @unresolved, $anchor->{alias};
        }

        $cursor = $anchor->{end} + 1;
    }

    # Parse a trailing segment too. This supports country-first strings such as
    # "germany-berlin" while ignoring trailing words like "remote" and "or".
    if ($cursor <= $#tokens) {
        my @tail = @tokens[$cursor .. $#tokens];
        my ($found, $unknown) = $self->_parse_area_segment(\@tail, $last_country);
        push @locations, @$found;
        push @unresolved, @$unknown;
    }

    @locations = @{ _dedupe_locations(\@locations) };
    @unresolved = _unique(@unresolved);

    my $status = @unresolved
        ? (@locations ? 'partial' : 'unresolved')
        : (@locations ? 'resolved' : 'empty');

    return {
        status     => $status,
        locations  => \@locations,
        unresolved => \@unresolved,
    };
}

sub _build_indexes {
    my ($self, $data) = @_;

    my @country_aliases;

    for my $country (sort keys %$data) {
        my $country_data = $data->{$country};
        next unless ref($country_data) eq 'HASH';

        my $country_key = _normalize($country);
        _add_candidate($self->{exact}, $country_key, { country => $country_key });
        push @country_aliases, [$country_key, $country_key];

        for my $alias (@{ _as_array($country_data->{slugs}) }) {
            my $normal = _normalize($alias);
            next unless length $normal;
            _add_candidate($self->{exact}, $normal, { country => $country_key });

            # A root slug such as "vietnam-remote" is an exact alias, not a
            # country anchor inside a larger concatenated string.
            next if $normal =~ /(?:^|-)(?:remote|hybrid|onsite|on-site)(?:-|$)/;
            push @country_aliases, [$normal, $country_key];
        }

        for my $state (sort keys %$country_data) {
            next if $state eq 'slugs';
            my $state_data = $country_data->{$state};
            next unless ref($state_data) eq 'HASH';

            my $state_key = _normalize($state);
            my $candidate = { country => $country_key, state => $state_key };

            _add_candidate($self->{exact}, $state_key, $candidate);
            _add_candidate($self->{area_by_alias}, $state_key,
                { %$candidate, kind => 'state' });

            for my $alias (@{ _as_array($state_data->{slugs}) }) {
                my $normal = _normalize($alias);
                next unless length $normal;

                _add_candidate($self->{exact}, $normal, $candidate);
                _add_candidate($self->{area_by_alias}, $normal,
                    { %$candidate, kind => 'place' });

                # Also index a child slug with its trailing country alias removed.
                # Example: "hanoi-vietnam" becomes the area alias "hanoi".
                my $short = _strip_country_suffix($normal, $country_key, \@country_aliases);
                if (defined $short && length $short) {
                    _add_candidate($self->{area_by_alias}, $short,
                        { %$candidate, kind => 'place' });
                }
            }
        }
    }

    # Country aliases are collected before the tries are built, so child slugs
    # encountered early can still be stripped using every country's aliases.
    # Rebuild area aliases to add suffix-stripped variants with the full alias list.
    for my $country (sort keys %$data) {
        my $country_data = $data->{$country};
        next unless ref($country_data) eq 'HASH';
        my $country_key = _normalize($country);

        for my $state (grep { $_ ne 'slugs' } sort keys %$country_data) {
            my $state_data = $country_data->{$state};
            next unless ref($state_data) eq 'HASH';
            my $candidate = {
                country => $country_key,
                state   => _normalize($state),
                kind    => 'place',
            };
            for my $alias (@{ _as_array($state_data->{slugs}) }) {
                my $normal = _normalize($alias);
                my $short = _strip_country_suffix($normal, $country_key, \@country_aliases);
                _add_candidate($self->{area_by_alias}, $short, $candidate)
                    if defined($short) && length($short);
            }
        }
    }

    # Only add a short country alias as a parser anchor if it is not itself a
    # generic connector/reserved word.
    for my $entry (@country_aliases) {
        my ($alias, $country) = @$entry;
        next unless length $alias;
        _trie_add($self->{country_trie}, $alias, { country => $country });
    }

    for my $alias (keys %{ $self->{area_by_alias} }) {
        next unless length $alias;
        for my $candidate (@{ $self->{area_by_alias}{$alias} }) {
            my @parts = split /-/, $alias;
            my $short_state_code = @parts == 1 && length($alias) == 2
                && defined $candidate->{state};
            next if _is_reserved_only_alias($alias) && !$short_state_code;
            _trie_add($self->{area_trie}, $alias, $candidate);
        }
    }
}

sub _country_anchors {
    my ($self, $tokens) = @_;
    my @raw;

    for (my $i = 0; $i < @$tokens;) {
        my ($end, $values) = _longest_trie_match($self->{country_trie}, $tokens, $i);
        if (defined $end) {
            my @countries = _unique(map { $_->{country} } @$values);
            push @raw, {
                start     => $i,
                end       => $end,
                countries => \@countries,
                alias     => join('-', @$tokens[$i .. $end]),
            };
            $i = $end + 1;
        } else {
            $i++;
        }
    }

    # Disambiguate country/state homonyms. For example, "georgia" can be a
    # country, but in "atlanta-georgia-united-states" it is a US state.
    my @anchors;
    CANDIDATE:
    for my $candidate (@raw) {
        my $alias = $candidate->{alias};
        my $area_values = $self->{area_by_alias}{$alias} || [];

        for my $area (@$area_values) {
            my $area_country = $area->{country};
            next if grep { $_ eq $area_country } @{ $candidate->{countries} };

            my $later_country = 0;
            for my $later (@raw) {
                next unless $later->{start} > $candidate->{end};
                $later_country = 1
                    if grep { $_ eq $area_country } @{ $later->{countries} };
            }
            next unless $later_country;

            # Require positive local context before treating the homonym as a
            # state. "Atlanta-Georgia-USA" is supported; "Georgia-USA" alone
            # could still mean two countries.
            my $prior_support = 0;
            for my $start (0 .. $candidate->{start} - 1) {
                my ($end, $prior_values) = _longest_trie_match(
                    $self->{area_trie}, $tokens, $start
                );
                next unless defined($end) && $end < $candidate->{start};
                $prior_support = 1 if grep {
                    ($_->{country} // '') eq $area_country
                        && ($_->{state} // '') eq ($area->{state} // '')
                        && ($_->{kind} // '') eq 'place'
                } @$prior_values;
                last if $prior_support;
            }
            next CANDIDATE if $prior_support;
        }
        my %resolved = %$candidate;
        if (@{ $candidate->{countries} } == 1) {
            $resolved{country} = $candidate->{countries}[0];
        }
        push @anchors, \%resolved;
    }

    # If two surviving anchors overlap, retain the first (longest-at-position
    # matching already removes most overlaps).
    return @anchors;
}

sub _parse_area_segment {
    my ($self, $tokens, $expected_country) = @_;
    my (@found, @unknown);
    return (\@found, \@unknown) unless @$tokens;

    my @clean = @$tokens;
    return (\@found, \@unknown) unless @clean;

    my $i = 0;
    my $previous_was_place = 0;

    while ($i < @clean) {
        my ($end, $values, $alias) = _longest_area_match(
            $self->{area_trie}, \@clean, $i, $previous_was_place
        );

        if (defined $end) {
            my @candidates = @$values;
            my @countries = _unique(map { $_->{country} } @candidates);
            my @matching = @candidates;

            # A unique city/state mapping is stronger than the position of a
            # later country anchor. Use the anchor only to disambiguate homonyms.
            if (@countries > 1) {
                @matching = defined($expected_country)
                    ? grep { $_->{country} eq $expected_country } @candidates
                    : ();
            }

            if (!@matching) {
                push @unknown, $alias;
                $previous_was_place = 0;
            } else {
                push @found, map {
                    my %copy = (country => $_->{country});
                    $copy{state} = $_->{state} if defined $_->{state};
                    \%copy;
                } @matching;
                $previous_was_place = grep { ($_->{kind} // '') eq 'place' } @matching;
            }
            $i = $end + 1;
        } else {
            # Connectors and workplace words are ignored only after attempting
            # an alias match, so aliases such as "hanoi-or-ho-chi-minh-city"
            # remain matchable. A two-letter state code is only accepted after
            # a recognized place alias.
            push @unknown, $clean[$i] unless _is_connector($clean[$i]);
            $previous_was_place = 0 unless _is_connector($clean[$i]);
            $i++;
        }
    }

    return (_dedupe_locations(\@found), \@unknown);
}

sub _longest_area_match {
    my ($trie, $tokens, $start, $previous_was_place) = @_;
    my $node = $trie;
    my ($best_end, $best_values, $best_alias);

    for (my $i = $start; $i < @$tokens; $i++) {
        last unless exists $node->{ $tokens->[$i] };
        $node = $node->{ $tokens->[$i] };
        next unless $node->{_values};

        my @values = @{ $node->{_values} };
        # A standalone two-letter state code is only meaningful after a place
        # name. A longer composite alias (for example "new-york-ny") is safe.
        next if $i == $start && length($tokens->[$i]) == 2 && !$previous_was_place;

        $best_end = $i;
        $best_values = \@values;
        $best_alias = join('-', @$tokens[$start .. $i]);
    }

    return ($best_end, $best_values, $best_alias);
}

sub _longest_trie_match {
    my ($trie, $tokens, $start) = @_;
    my $node = $trie;
    my ($best_end, $best_values);

    for (my $i = $start; $i < @$tokens; $i++) {
        last unless exists $node->{ $tokens->[$i] };
        $node = $node->{ $tokens->[$i] };
        if ($node->{_values}) {
            $best_end = $i;
            $best_values = $node->{_values};
        }
    }
    return ($best_end, $best_values);
}

sub _trie_add {
    my ($trie, $alias, $value) = @_;
    my @parts = split /-+/, $alias;
    my $node = $trie;
    for my $part (@parts) {
        $node = ($node->{$part} ||= {});
    }
    $node->{_values} ||= [];
    push @{ $node->{_values} }, $value
        unless grep {
            ($_->{country} // '') eq ($value->{country} // '')
                && ($_->{state} // '') eq ($value->{state} // '')
                && ($_->{kind} // '') eq ($value->{kind} // '')
        } @{ $node->{_values} };
}

sub _add_candidate {
    my ($index, $alias, $candidate) = @_;
    return unless defined($alias) && length($alias);
    $index->{$alias} ||= [];
    push @{ $index->{$alias} }, $candidate
        unless grep {
            ($_->{country} // '') eq ($candidate->{country} // '')
                && ($_->{state} // '') eq ($candidate->{state} // '')
                && ($_->{kind} // '') eq ($candidate->{kind} // '')
        } @{ $index->{$alias} };
}

sub _strip_country_suffix {
    my ($slug, $country, $country_aliases) = @_;
    return undef unless defined $slug;

    my %seen;
    my @aliases = sort {
        scalar(split /-/, $b->[0]) <=> scalar(split /-/, $a->[0])
            || length($b->[0]) <=> length($a->[0])
    } grep { $_->[1] eq $country } @$country_aliases;

    for my $entry (@aliases) {
        my $suffix = $entry->[0];
        next if $seen{$suffix}++;
        return '' if $slug eq $suffix;
        return substr($slug, 0, length($slug) - length($suffix) - 1)
            if $slug =~ /-\Q$suffix\E$/;
    }
    return $slug;
}

sub _normalize {
    my ($value) = @_;
    return '' unless defined $value;
    $value = lc $value;
    $value =~ s/ß/ss/g;
    $value =~ s/æ/ae/g;
    $value =~ s/ø/o/g;
    $value =~ s/ł/l/g;
    $value =~ s/đ/d/g;
    $value =~ s/ð/d/g;
    $value =~ s/þ/th/g;
    $value = NFD($value);
    $value =~ s/\pM//g;
    $value =~ s/[^a-z0-9]+/-/g;
    $value =~ s/^-|-$//g;
    $value =~ s/-{2,}/-/g;
    return $value;
}

sub _is_connector {
    my ($token) = @_;
    return $token =~ /\A(?:remote|within|or|and|hybrid|onsite|on-site|in|multiple|locations)\z/;
}

sub _is_reserved_only_alias {
    my ($alias) = @_;
    my @tokens = split /-/, $alias;
    return @tokens && !grep { !_is_connector($_) } @tokens;
}

sub _as_array {
    my ($value) = @_;
    return [] unless defined $value;
    return $value if ref($value) eq 'ARRAY';
    return [$value];
}

sub _unique {
    my %seen;
    return grep { defined($_) && !$seen{$_}++ } @_;
}

sub _dedupe_locations {
    my ($locations) = @_;
    my %seen;
    my @out;
    for my $loc (@$locations) {
        next unless ref($loc) eq 'HASH' && defined $loc->{country};
        my $key = $loc->{country} . "\x1f" . ($loc->{state} // '');
        next if $seen{$key}++;
        my %copy = (country => $loc->{country});
        $copy{state} = $loc->{state} if defined $loc->{state};
        push @out, \%copy;
    }
    return \@out;
}

1;
