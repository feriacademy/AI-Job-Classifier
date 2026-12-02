#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../../src/perl/lib";
use Digest::SHA qw(sha1_hex);
use DBI;
use DepCache;

my $H_PROMPT_A = sha1_hex('prompt A bytes');
my $H_PROMPT_B = sha1_hex('prompt B bytes');
my $H_EX_A     = sha1_hex('[]');
my $H_EX_B     = sha1_hex('[{}]');

# Fresh DB path in a tempdir that CLEANUP removes at end of scope.
sub fresh_db { return tempdir(CLEANUP => 1) . '/cache.db' }

sub mk {
    my ($db, %o) = @_;
    return DepCache->new(
        path          => $db,
        model         => $o{model}         // 'test-model:1.0',
        prompt_path   => $o{prompt_path}   // '/data/prompt.md',
        prompt_hash   => $o{prompt_hash}   // $H_PROMPT_A,
        examples_path => $o{examples_path} // '/data/examples.json',
        examples_hash => $o{examples_hash} // $H_EX_A,
    );
}

# --- Empty cache -----------------------------------------------------
{
    my $db = fresh_db();
    is(mk($db)->get('T', 'D', 'R'), undef, 'empty cache: get returns undef');
}

# --- Set / persistence / normalization (shared DB) ------------------
{
    my $db = fresh_db();

    mk($db)->set('Backend Eng', 'Eng', 'Team', 'engineering-technology', 'mock reason');

    is_deeply(mk($db)->get('Backend Eng', 'Eng', 'Team'),
              ['engineering-technology', 'mock reason'],
              'set + get roundtrip');
    is_deeply(mk($db)->get('Backend Eng', 'Eng', 'Team'),
              ['engineering-technology', 'mock reason'],
              'persistence: reopened object sees old row');
    is_deeply(mk($db)->get('backend  eng', 'ENG', 'team'),
              ['engineering-technology', 'mock reason'],
              'normalization: similar records hit the same key');
}

# --- Different model -> different namespace -------------------------
{
    my $db = fresh_db();
    my $a = mk($db);
    $a->set('T', 'D', 'R', 'grp', 'reason');
    my $b = mk($db, model => 'other-model:2.0');
    isnt($a->namespace, $b->namespace, 'different model: distinct namespace');
    is($b->get('T', 'D', 'R'), undef,
       'different model: does not see original namespace rows');
}

# --- Different prompt content -> different namespace ----------------
{
    my $db = fresh_db();
    my $a = mk($db);
    $a->set('T', 'D', 'R', 'grp', 'reason');
    my $b = mk($db, prompt_hash => $H_PROMPT_B);
    isnt($a->namespace, $b->namespace, 'different prompt: distinct namespace');
    is($b->get('T', 'D', 'R'), undef,
       'different prompt: does not see original namespace rows');
}

# --- Same content, different paths = same namespace -----------------
{
    my $db = fresh_db();
    my $a = mk($db, prompt_path => '/a/prompt.md');
    my $b = mk($db, prompt_path => '/b/prompt.md');
    is($a->namespace, $b->namespace,
       'content-based: paths differ, content matches -> same namespace');
}

# --- Namespace isolation (shared DB) -------------------------------
{
    my $db = fresh_db();
    my $a = mk($db);
    my $b = mk($db, model => 'iso-model:9');
    $a->set('T1', 'D1', 'R1', 'grp-a', 'reason-a');
    is($b->get('T1', 'D1', 'R1'), undef, 'isolation: B cannot see A\'s rows');
    $b->set('T1', 'D1', 'R1', 'grp-b', 'reason-b');
    is_deeply($a->get('T1', 'D1', 'R1'), ['grp-a', 'reason-a'],
              'isolation: B write did not touch A');
    is_deeply($b->get('T1', 'D1', 'R1'), ['grp-b', 'reason-b'],
              'isolation: B has its own value');
}

# --- Required-argument validation ----------------------------------
{
    my $db = fresh_db();

    eval {
        DepCache->new(path => $db, model => '',
                      prompt_path => '/p', prompt_hash => 'x',
                      examples_path => '/e', examples_hash => 'x');
    };
    like($@, qr/model required/, 'empty model rejected');

    eval {
        DepCache->new(path => $db, model => 'm',
                      prompt_path => '/p', prompt_hash => '',
                      examples_path => '/e', examples_hash => 'x');
    };
    like($@, qr/prompt_hash required/, 'empty prompt_hash rejected');

    ok(! -e $db, 'validation failures never touched the DB');
}

done_testing;
