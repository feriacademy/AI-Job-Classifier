package LocationSlugParser;

=pod
# LocationSlugParser

`LocationSlugParser` parses concatenated location slugs against a hierarchical
location dictionary. It supports aliases at every hierarchy level, multi-place
strings, country and parent context, and ambiguous aliases.

## Usage

```perl
use LocationSlugParser;

my $parser = LocationSlugParser->new(
    file   => 'locations.json',
    levels => {
        1 => 'country',
        2 => 'state',
        3 => 'city',
    },
);

my $result = $parser->parse('san-francisco-ca-new-york-city-ny');
```

A hash reference can be passed instead of a file:

```perl
my $parser = LocationSlugParser->new(
    data   => $location_data,
    levels => { 1 => 'country', 2 => 'state', 3 => 'city' },
);
```

Only values in explicit `slugs` arrays are searchable. JSON object keys define
the canonical hierarchy returned in each result; they are not added as aliases.

## Matching behaviour

The parser builds two tries from the dictionary:

- A top-down trie for ancestor-to-descendant sequences.
- A bottom-up trie for descendant-to-ancestor sequences.

Each trie contains single-node aliases and hierarchy sequences beginning at any
level. It includes contiguous path sequences (for example,
`country-state-city` and `city-state-country`) and direct ancestor/descendant
pairs. The latter preserve qualified forms such as `city-country` when an
intermediate state or region exists in the hierarchy.

Input is scanned from left to right. At each unmatched token, both tries are
checked and the longest match is selected. The scanner then advances past the
entire matched span. **A token consumed by one match is never reused in a later
match.** This prevents suffixes such as `ca`, `ms`, and `tn` from being
misinterpreted as separate country aliases after they have already been used as
part of a city/state sequence.

The `matched-slug` result field contains the complete normalized input sequence
that was consumed, not just one of the component aliases.

## Results

The parser returns:

```perl
{
    status     => 'resolved', # resolved, partial, unresolved, or empty
    locations  => [ ... ],
    equivocals => [ ... ],
    unresolved => [ ... ],
}
```

A match with multiple valid interpretations is kept in one `equivocals` group.
A known match plus unrecognised tokens produces `partial`; unrecognised-only
input produces `unresolved`. Workplace qualifiers such as `remote` are ignored
when they are not part of a recognised slug.

Parent locations are collapsed when a more specific child location is also
matched. Explicit country and parent aliases can provide context to disambiguate
nearby matches without creating duplicate parent results.

## Tests

Run the test suite from this directory:

```sh
prove -v t/LocationSlugParser.t
```
=cut

use strict;
use warnings;
use utf8;

use JSON::PP qw(decode_json);
use Unicode::Normalize qw(NFD);

our $VERSION = '0.5.0';

# These words are ignored only when they are not part of a recognised slug.
my %IGNORED_TOKEN = map { $_ => 1 } qw(
    and any anywhere at from home hybrid in locations multiple office
    on remote site onsite or work within
);

sub new {
    my ($class, %args) = @_;

    my $data = _load_dictionary(%args);
    my $levels = $args{levels} || { 1 => 'country', 2 => 'state' };

    die "levels must be a HASH reference\n" unless ref($levels) eq 'HASH';

    my $self = bless {
        levels          => { %$levels },
        top_down_trie   => {},
        bottom_up_trie  => {},
    }, $class;

    $self->_index_dictionary($data);
    return $self;
}

sub parse {
    my ($self, $raw) = @_;

    my $normalized = _normalize($raw // '');
    return _empty_result() unless length $normalized;

    my @tokens = split /-+/, $normalized;
    return _empty_result() unless @tokens;

    # Each input token can belong to at most one match. At every unmatched
    # position, compare both directional tries and take the longest match.
    my @matches = $self->_scan_tokens(\@tokens);

    # Context is applied after matching. It can narrow ambiguous candidates,
    # but it never changes which input tokens were consumed by a match.
    my $used_country_anchors = _apply_country_context(\@matches);
    _apply_area_hierarchy_contexts(\@matches);

    my @unresolved = _unmatched_tokens(\@tokens, \@matches);

    # Explicit parent aliases remain recognised, but a more specific child
    # result replaces a redundant parent result in the public output.
    _remove_redundant_parents(\@matches);

    @matches = grep {
        my $match_id = _match_id($_);
        !($used_country_anchors->{$match_id} && _is_country_only_match($_));
    } @matches;

    @matches = sort {
        $a->{start} <=> $b->{start}
            || $a->{end} <=> $b->{end}
            || $a->{alias} cmp $b->{alias}
    } @matches;

    return _build_result(\@matches, \@unresolved);
}

# ---------------------------------------------------------------------------
# Dictionary loading and indexing
# ---------------------------------------------------------------------------

sub _load_dictionary {
    my (%args) = @_;

    return $args{data} if ref($args{data}) eq 'HASH';

    die "Pass either data => HASH or file => PATH\n" unless $args{file};

    open my $fh, '<:encoding(UTF-8)', $args{file}
        or die "Cannot open $args{file}: $!\n";

    local $/;
    my $data = decode_json(<$fh>);
    close $fh;

    die "The location dictionary must have a HASH at its root\n"
        unless ref($data) eq 'HASH';

    return $data;
}

sub _index_dictionary {
    my ($self, $data) = @_;

    for my $country_key (sort keys %$data) {
        my $country_node = $data->{$country_key};
        next unless ref($country_node) eq 'HASH';

        my $country_record = $self->_make_record([ [ 1, $country_key ] ]);
        my $country_node_info = {
            depth  => 1,
            key    => $country_key,
            record => $country_record,
            slugs  => _node_slugs($country_node),
        };

        my @path = ($country_node_info);
        $self->_index_path_sequences(\@path);
        $self->_walk_areas($country_node, \@path, 2);
    }
}

sub _walk_areas {
    my ($self, $node, $path, $depth) = @_;

    for my $key (sort keys %$node) {
        next if $key eq 'slugs';

        my $child = $node->{$key};
        next unless ref($child) eq 'HASH';

        my @record_path = map {
            [ $_->{depth}, $_->{key} ]
        } @$path;
        push @record_path, [ $depth, $key ];

        my $child_info = {
            depth  => $depth,
            key    => $key,
            record => $self->_make_record(\@record_path),
            slugs  => _node_slugs($child),
        };

        my @child_path = (@$path, $child_info);
        $self->_index_path_sequences(\@child_path);
        $self->_walk_areas($child, \@child_path, $depth + 1);
    }
}

sub _node_slugs {
    my ($node) = @_;
    my %seen;

    return [ grep { length($_) && !$seen{$_}++ }
        map { _normalize($_) }
        @{ _as_array($node->{slugs}) }
    ];
}

sub _index_path_sequences {
    my ($self, $path) = @_;
    my $last = $#$path;

    # Every explicit slug can match on its own at any hierarchy level.
    my $current = $path->[$last];
    _insert_sequence($self->{top_down_trie},  [ $current ], $current->{record});
    _insert_sequence($self->{bottom_up_trie}, [ $current ], $current->{record});

    # Add every contiguous ancestor-to-descendant sequence in both orders.
    # For example: country-state-city and city-state-country.
    for my $start (0 .. $last - 1) {
        my @top_down = @$path[$start .. $last];
        my @bottom_up = reverse @top_down;

        _insert_sequence(
            $self->{top_down_trie},
            \@top_down,
            $current->{record},
        );
        _insert_sequence(
            $self->{bottom_up_trie},
            \@bottom_up,
            $current->{record},
        );

        # Preserve qualified aliases such as city-country when the hierarchy
        # has intermediate levels (for example city -> state -> country).
        # These endpoint pairs are also indexed in both directions.
        if ($last - $start > 1) {
            my @endpoints = ($path->[$start], $current);
            _insert_sequence(
                $self->{top_down_trie},
                \@endpoints,
                $current->{record},
            );
            _insert_sequence(
                $self->{bottom_up_trie},
                [ reverse @endpoints ],
                $current->{record},
            );
        }
    }
}

sub _insert_sequence {
    my ($trie, $nodes, $result_record) = @_;

    # A sequence cannot be formed when one of its hierarchy nodes has no
    # explicit slugs. Endpoint pairs above still allow a qualified match that
    # skips such an intermediate node.
    return if grep { !@{ $_->{slugs} } } @$nodes;

    my @mentioned_depths = map { $_->{depth} } @$nodes;
    _insert_slug_combinations(
        $trie,
        $nodes,
        $result_record,
        \@mentioned_depths,
        0,
        [],
    );
}

sub _insert_slug_combinations {
    my ($trie, $nodes, $record, $mentioned_depths, $index, $chosen) = @_;

    if ($index == @$nodes) {
        my $alias = join '-', @$chosen;
        _add_trie_candidate($trie, $alias, $record, $mentioned_depths);
        return;
    }

    for my $slug (@{ $nodes->[$index]{slugs} }) {
        push @$chosen, $slug;
        _insert_slug_combinations(
            $trie,
            $nodes,
            $record,
            $mentioned_depths,
            $index + 1,
            $chosen,
        );
        pop @$chosen;
    }
}

sub _make_record {
    my ($self, $path) = @_;

    my (%fields, @canonical_path);
    for my $part (@$path) {
        my ($depth, $value) = @$part;
        my $field = $self->{levels}{$depth} // "level-$depth";
        my $canonical = _normalize($value);

        $fields{$field} = $canonical;
        push @canonical_path, $canonical;
    }

    return {
        fields     => \%fields,
        country_id => $canonical_path[0],
        depth      => scalar @canonical_path,
        path       => \@canonical_path,
    };
}

# ---------------------------------------------------------------------------
# Trie matching
# ---------------------------------------------------------------------------

sub _scan_tokens {
    my ($self, $tokens) = @_;
    my @matches;
    my $position = 0;

    while ($position <= $#$tokens) {
        my ($top_end, $top_terminal) = _longest_match(
            $self->{top_down_trie}, $tokens, $position,
        );
        my ($bottom_end, $bottom_terminal) = _longest_match(
            $self->{bottom_up_trie}, $tokens, $position,
        );

        my $best_end = _later_end($top_end, $bottom_end);
        if (!defined $best_end) {
            $position++;
            next;
        }

        my @candidates;
        push @candidates, _terminal_candidates($top_terminal)
            if defined $top_end && $top_end == $best_end;
        push @candidates, _terminal_candidates($bottom_terminal)
            if defined $bottom_end && $bottom_end == $best_end;

        my $alias = join '-', @$tokens[$position .. $best_end];
        push @matches, {
            start      => $position,
            end        => $best_end,
            alias      => $alias,
            candidates => [ _dedupe_candidates(@candidates) ],
        };

        # Consumed tokens are never considered again, even if a suffix is
        # independently a valid country or region alias.
        $position = $best_end + 1;
    }

    return @matches;
}

sub _later_end {
    my ($left, $right) = @_;
    return $right unless defined $left;
    return $left unless defined $right;
    return $left > $right ? $left : $right;
}

sub _longest_match {
    my ($trie, $tokens, $start) = @_;
    my $node = $trie;
    my ($best_end, $best_terminal);

    for my $index ($start .. $#$tokens) {
        my $token = $tokens->[$index];
        last unless exists $node->{$token};

        $node = $node->{$token};
        if ($node->{_candidates}) {
            $best_end = $index;
            $best_terminal = $node;
        }
    }

    return ($best_end, $best_terminal);
}

sub _terminal_candidates {
    my ($terminal) = @_;
    return () unless $terminal && $terminal->{_candidates};

    return map {
        my $stored = $terminal->{_candidates}{$_};
        {
            record           => $stored->{record},
            mentioned_depths => { %{ $stored->{mentioned_depths} } },
        }
    } sort keys %{ $terminal->{_candidates} };
}

sub _add_trie_candidate {
    my ($trie, $alias, $record, $mentioned_depths) = @_;
    my $node = $trie;

    for my $token (split /-+/, $alias) {
        $node = ($node->{$token} ||= {});
    }

    my $record_key = _record_key($record);
    my $candidate = $node->{_candidates}{$record_key} ||= {
        record            => $record,
        mentioned_depths => {},
    };

    $candidate->{mentioned_depths}{$_} = 1 for @$mentioned_depths;
}

# ---------------------------------------------------------------------------
# Context and hierarchy resolution
# ---------------------------------------------------------------------------

sub _apply_country_context {
    my ($matches) = @_;
    my @anchors;

    for my $match (@$matches) {
        my @country_mentions = grep {
            $_->{mentioned_depths}{1}
        } @{ $match->{candidates} };

        next unless @country_mentions;

        # A one-token alias such as "Georgia" can mean either a country or a
        # state. Do not treat that ambiguous token as a country anchor.
        my $is_single_token = $match->{start} == $match->{end};
        my $has_non_country_candidate = grep {
            $_->{record}{depth} > 1
        } @{ $match->{candidates} };
        next if $is_single_token && $has_non_country_candidate;

        my %country_ids = map {
            $_->{record}{country_id} => 1
        } @country_mentions;

        push @anchors, {
            match       => $match,
            country_ids => [ sort keys %country_ids ],
        };
    }

    my %used_country_anchors;

    for my $target (@$matches) {
        my @nearby_anchors = grep {
            _match_id($_->{match}) ne _match_id($target)
        } @anchors;
        next unless @nearby_anchors;

        my %all_country_ids = map {
            $_ => 1
        } map { @{ $_->{country_ids} } } @nearby_anchors;

        my @selected_anchors;
        if (keys(%all_country_ids) == 1) {
            @selected_anchors = @nearby_anchors;
        }
        else {
            my @ranked = map {
                [ _distance($target, $_->{match}), $_ ]
            } @nearby_anchors;
            @ranked = sort { $a->[0] <=> $b->[0] } @ranked;

            my $nearest_distance = $ranked[0][0];
            @selected_anchors = map { $_->[1] }
                grep { $_->[0] == $nearest_distance } @ranked;
        }

        my %context_countries = map {
            $_ => 1
        } map { @{ $_->{country_ids} } } @selected_anchors;

        my @compatible = grep {
            $context_countries{ $_->{record}{country_id} }
        } @{ $target->{candidates} };

        # Context narrows a match only when at least one candidate is
        # compatible. Otherwise retain the original interpretations.
        next unless @compatible;

        $target->{candidates} = [ _dedupe_candidates(@compatible) ];
        $used_country_anchors{ _match_id($_->{match}) } = 1
            for @selected_anchors;
    }

    return \%used_country_anchors;
}

sub _apply_area_hierarchy_contexts {
    my ($matches) = @_;

    # A separate parent alias can disambiguate a child alias when the input
    # contains intervening text that prevents a single composite match.
    for my $child_match (@$matches) {
        my @parent_matches;

        for my $possible_parent (@$matches) {
            next if _match_id($possible_parent) eq _match_id($child_match);

            my @parent_records = grep {
                my $parent = $_->{record};
                scalar grep {
                    _is_ancestor($parent, $_->{record})
                } @{ $child_match->{candidates} }
            } @{ $possible_parent->{candidates} };

            next unless @parent_records;

            push @parent_matches, {
                distance => _distance($child_match, $possible_parent),
                records  => [ map { $_->{record} } @parent_records ],
            };
        }

        next unless @parent_matches;

        @parent_matches = sort {
            $a->{distance} <=> $b->{distance}
        } @parent_matches;

        my $nearest_distance = $parent_matches[0]{distance};
        my @nearest_parents = map { @{ $_->{records} } }
            grep { $_->{distance} == $nearest_distance } @parent_matches;
        @nearest_parents = _dedupe_records(@nearest_parents);

        my @compatible_children = grep {
            my $child = $_->{record};
            scalar grep { _is_ancestor($_, $child) } @nearest_parents
        } @{ $child_match->{candidates} };

        $child_match->{candidates} = [ _dedupe_candidates(@compatible_children) ]
            if @compatible_children;
    }

    # Preserve only parent interpretations that actually qualify a matched
    # child. This is useful when an alias is ambiguous at several levels.
    for my $parent_match (@$matches) {
        my @compatible_parents = grep {
            my $parent = $_->{record};
            my $has_child = 0;

            for my $child_match (@$matches) {
                next if _match_id($child_match) eq _match_id($parent_match);

                if (grep { _is_ancestor($parent, $_->{record}) }
                    @{ $child_match->{candidates} }) {
                    $has_child = 1;
                    last;
                }
            }

            $has_child;
        } @{ $parent_match->{candidates} };

        $parent_match->{candidates} = [ _dedupe_candidates(@compatible_parents) ]
            if @compatible_parents;
    }
}

sub _remove_redundant_parents {
    my ($matches) = @_;

    for my $parent_match (@$matches) {
        my @kept;

        CANDIDATE:
        for my $parent_candidate (@{ $parent_match->{candidates} }) {
            my $parent = $parent_candidate->{record};

            for my $child_match (@$matches) {
                next if _match_id($child_match) eq _match_id($parent_match);

                for my $child_candidate (@{ $child_match->{candidates} }) {
                    my $child = $child_candidate->{record};
                    next unless $child->{depth} > $parent->{depth};
                    next unless _is_ancestor($parent, $child);
                    next CANDIDATE;
                }
            }

            push @kept, $parent_candidate;
        }

        $parent_match->{candidates} = \@kept;
    }

    @$matches = grep { @{ $_->{candidates} } } @$matches;
}

sub _is_ancestor {
    my ($parent, $child) = @_;

    return 0 if $parent->{depth} >= $child->{depth};

    for my $index (0 .. $#{ $parent->{path} }) {
        return 0 if $parent->{path}[$index] ne $child->{path}[$index];
    }

    return 1;
}

sub _is_country_only_match {
    my ($match) = @_;
    return !grep { $_->{record}{depth} > 1 } @{ $match->{candidates} };
}

# ---------------------------------------------------------------------------
# Result construction and helpers
# ---------------------------------------------------------------------------

sub _unmatched_tokens {
    my ($tokens, $matches) = @_;
    my @covered = (0) x @$tokens;

    for my $match (@$matches) {
        $covered[$_] = 1 for $match->{start} .. $match->{end};
    }

    my @unknown;
    for my $index (0 .. $#$tokens) {
        next if $covered[$index];
        next if $IGNORED_TOKEN{ $tokens->[$index] };
        push @unknown, $tokens->[$index];
    }

    my %seen;
    return grep { !$seen{$_}++ } @unknown;
}

sub _build_result {
    my ($matches, $unresolved) = @_;
    my (@locations, @equivocals);

    for my $match (@$matches) {
        my @records = _most_specific_records(
            _dedupe_records(map { $_->{record} } @{ $match->{candidates} || [] })
        );
        next unless @records;

        my @public = map {
            +{
                %{ $_->{fields} },
                'matched-slug' => $match->{alias},
            }
        } @records;

        if (@public > 1) {
            push @equivocals, \@public;
        }
        else {
            push @locations, $public[0];
        }
    }

    @locations = _dedupe_public(@locations);

    my $has_location = @locations || @equivocals;
    my $status = @$unresolved
        ? ($has_location ? 'partial' : 'unresolved')
        : ($has_location ? 'resolved' : 'empty');

    return {
        status     => $status,
        locations  => \@locations,
        equivocals => \@equivocals,
        unresolved => [ @$unresolved ],
    };
}

sub _most_specific_records {
    my (@records) = @_;
    my @specific;

    CANDIDATE:
    for my $record (@records) {
        for my $other (@records) {
            next if _record_key($other) eq _record_key($record);
            next unless $other->{depth} > $record->{depth};
            next unless _is_ancestor($record, $other);
            next CANDIDATE;
        }

        push @specific, $record;
    }

    return @specific;
}

sub _empty_result {
    return {
        status     => 'empty',
        locations  => [],
        equivocals => [],
        unresolved => [],
    };
}

sub _dedupe_candidates {
    my %by_record;

    for my $candidate (@_) {
        my $key = _record_key($candidate->{record});
        my $stored = $by_record{$key} ||= {
            record            => $candidate->{record},
            mentioned_depths => {},
        };

        $stored->{mentioned_depths}{$_} = 1
            for keys %{ $candidate->{mentioned_depths} || {} };
    }

    return map { $by_record{$_} } sort keys %by_record;
}

sub _dedupe_records {
    my %seen;
    return grep { !$seen{ _record_key($_) }++ } @_;
}

sub _dedupe_public {
    my %seen;
    my @unique;

    for my $location (@_) {
        my $signature = join "\x1e", map {
            $_ . '=' . ($location->{$_} // '')
        } sort keys %$location;

        push @unique, $location unless $seen{$signature}++;
    }

    return @unique;
}

sub _record_key {
    my ($record) = @_;
    return join "\x1e", @{ $record->{path} };
}

sub _as_array {
    return [] unless defined $_[0];
    return ref($_[0]) eq 'ARRAY' ? $_[0] : [ $_[0] ];
}

sub _normalize {
    my ($value) = @_;
    return '' unless defined $value;

    $value = lc $value;
    $value =~ s/ß/ss/g;
    $value = NFD($value);
    $value =~ s/\pM//g;
    $value =~ s/[^a-z0-9]+/-/g;
    $value =~ s/^-|-$//g;
    $value =~ s/-{2,}/-/g;

    return $value;
}

sub _distance {
    my ($left, $right) = @_;

    return 0 if _overlaps($left, $right);
    return $left->{start} - $right->{end} - 1
        if $right->{end} < $left->{start};
    return $right->{start} - $left->{end} - 1;
}

sub _overlaps {
    my ($left, $right) = @_;
    return $left->{start} <= $right->{end}
        && $right->{start} <= $left->{end};
}

sub _match_id {
    my ($match) = @_;
    return join ':', $match->{start}, $match->{end}, $match->{alias};
}

1;
