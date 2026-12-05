#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../../src/perl/lib";
use Cache;

sub fresh_db { tempdir(CLEANUP => 1) . '/cache.db' }

my %base = (
    model         => 'test-model:1.0',
    prompt_path   => '/data/p.md',
    prompt_hash   => 'ph',
    examples_path => '/data/e.json',
    examples_hash => 'eh',
);

# --- Disabled cache: no path ----------------------------------------
{
    my $c = Cache->new(kind => 'dep', nkeys => 3, nvals => 2);
    is($c->get('a', 'b', 'c'), undef, 'disabled: get returns undef');
    ok(!eval { $c->set('a', 'b', 'c', 'v1', 'v2') },
       'disabled: set does not die (silently ignores)')
        or diag($@);
}

# --- Roundtrip, 3-key / 2-val --------------------------------------
{
    my $db = fresh_db();
    my $c = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    $c->set('T', 'D', 'M', 'grp', 'reason');
    is_deeply($c->get('T', 'D', 'M'), ['grp', 'reason'], 'dep: roundtrip');
}

# --- Roundtrip, 4-key / 5-val --------------------------------------
{
    my $db = fresh_db();
    my $c = Cache->new(kind => 'loc', nkeys => 4, nvals => 5, path => $db, %base);
    $c->set('T', 'L', 'true', 'Remote', 'remote', 'countries', 'DE,FR', '', 'reason');
    is_deeply($c->get('T', 'L', 'true', 'Remote'),
              ['remote', 'countries', 'DE,FR', '', 'reason'],
              'loc: roundtrip');
}

# --- Persistence across instances ----------------------------------
{
    my $db = fresh_db();
    Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base)
         ->set('T', 'D', 'M', 'g', 'r');
    my $c = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    is_deeply($c->get('T', 'D', 'M'), ['g', 'r'],
              'persistence: reopened instance sees row');
}

# --- Normalization: similar keys hash together ---------------------
{
    my $db = fresh_db();
    my $c = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    $c->set('Backend  Eng', 'ENG', 'Team', 'g', 'r');
    is_deeply($c->get('backend eng', 'eng', 'team'), ['g', 'r'],
              'normalization: case + whitespace collapse');
}

# --- Namespace isolation (same DB, different model) ----------------
{
    my $db = fresh_db();
    my $a = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    $a->set('T', 'D', 'M', 'g', 'r');
    my $b = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db,
                       %base, model => 'other:2.0');
    isnt($a->namespace, $b->namespace, 'isolation: distinct namespaces');
    is($b->get('T', 'D', 'M'), undef,  'isolation: B cannot see A');
}

# --- kind separation: dep and loc share DB, don't collide ---------
{
    my $db = fresh_db();
    my $dep = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    my $loc = Cache->new(kind => 'loc', nkeys => 4, nvals => 5, path => $db, %base);
    $dep->set('a', 'b', 'c', 'dep-val', 'x');
    $loc->set('a', 'b', 'c', 'd', 'loc-v1', 'loc-v2', 'loc-v3', 'loc-v4', 'loc-v5');
    is_deeply($dep->get('a', 'b', 'c'), ['dep-val', 'x'],
              'dep table unaffected by loc writes');
    is_deeply($loc->get('a', 'b', 'c', 'd'),
              ['loc-v1', 'loc-v2', 'loc-v3', 'loc-v4', 'loc-v5'],
              'loc table unaffected by dep writes');
}

# --- Arity validation ----------------------------------------------
{
    my $db = fresh_db();
    my $c = Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    eval { $c->get('a', 'b') };
    like($@, qr/expected 3 keys, got 2/, 'get: wrong key count dies');
    eval { $c->set('a', 'b', 'c', 'v1') };
    like($@, qr/expected 5 args, got 4/,  'set: wrong arg count dies');
}

# --- Kind arity locked after first use ------------------------------
{
    my $db = fresh_db();
    Cache->new(kind => 'dep', nkeys => 3, nvals => 2, path => $db, %base);
    eval {
        Cache->new(kind => 'dep', nkeys => 4, nvals => 5, path => $db, %base)
    };
    like($@, qr/registered as \(3,2\) but got \(4,5\)/,
         'kind arity is sticky in cache_kinds');
}

# --- DepCache shim still works -------------------------------------
{
    my $db = fresh_db();
    require DepCache;
    my $c = DepCache->new(path => $db, %base);
    $c->set('T', 'D', 'M', 'grp', 'reason');
    is_deeply($c->get('T', 'D', 'M'), ['grp', 'reason'],
              'DepCache shim: 3-key / 2-val contract preserved');
}

done_testing;
