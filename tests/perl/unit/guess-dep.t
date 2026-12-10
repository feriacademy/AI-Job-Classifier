#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json decode_json);
use Encode qw(encode);
use Text::CSV_XS;
use HTTP::Daemon;
use HTTP::Response;

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------
my $dir = tempdir(CLEANUP => 1);

my $examples = "$dir/examples.json";
my $depdef   = "$dir/dep.json";
my $prompt   = "$dir/prompt.md";
my $infile   = "$dir/in.csv";
my $errfile  = "$dir/err.txt";
my $reqfile  = "$dir/received.json";

open my $e, '>', $examples or die "examples: $!";
print $e encode_json([
    { title => 'X', department => '', team => '', reason => 'r', group => 'unclassified' },
]);
close $e;

open my $d, '>', $depdef or die "depdef: $!";
print $d encode_json({
    'Engineering & Technology' => 'software, data, platform',
    'Sales'                    => 'revenue',
});
close $d;

open my $p, '>', $prompt or die "prompt: $!";
print $p "Classify the job.\n";
close $p;

# 13-column input; distinct markers in cols 4/5/6.
my $row = join(',',
    'ats', 'Acme', '42', 'Senior Backend Engineer 🚀 München', '', 'Backend', 'ft', 'Berlin', 'false', 'onsite', '2026-11-01T00:00:00+00:00', 'http://x', '1',
);
open my $in, '>:encoding(UTF-8)', $infile or die "infile: $!";
print $in "$row\n";
close $in;

# ---------------------------------------------------------------------------
# Mock Ollama — forked child serves exactly one request, then exits.
# ---------------------------------------------------------------------------
my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
    or plan skip_all => 'cannot bind HTTP::Daemon';
my $url = $daemon->url . 'api/chat';

my $pid = fork;
die "fork failed: $!" unless defined $pid;

if ($pid == 0) {
    # ----- child -----
    local $SIG{ALRM} = sub { exit 1 };
    alarm 30;

    my $conn = $daemon->accept or exit 1;
    my $req  = $conn->get_request or exit 1;

    open my $rf, '>', $reqfile or exit 1;
    print $rf $req->content;
    close $rf;

    # Literal UTF-8 body (non-ASCII not \u-escaped) + charset header, which is
    # what a real Ollama reply looks like: LWP then hands the script decoded
    # character strings, so decoding them with a utf8-flagged decoder blows up.
    my $reply = encode('UTF-8', JSON::PP->new->ascii(0)->encode({
        message => {
            content => JSON::PP->new->ascii(0)->encode({
                group  => 'engineering-technology',
                reason => 'backend role with café vibe',
            }),
        },
    }));
    $conn->send_response(HTTP::Response->new(
        200, 'OK', ['Content-Type' => 'application/json; charset=utf-8'], $reply,
    ));
    $conn->close;
    exit 0;
}

# ----- parent -----
END { kill 'TERM', $pid if $pid && $pid > 0 }

my $cmd = join(' ',
    'perl', 'src/perl/guess-dep.pl',
    '-url', $url, '-m', 'mock',
    '-e', $examples, '-d', $depdef, '-p', $prompt,
    '-tc', 4, '-dc', 5, '-rc', 6,
) . " < $infile 2>$errfile";

my $out = qx{$cmd};
my $rc  = $? >> 8;

# Surface script stderr on failure — invaluable when the test goes red.
if ($rc != 0 && -s $errfile) {
    open my $eh, '<', $errfile or die $!;
    local $/; diag("script stderr:\n" . <$eh>);
    close $eh;
}

kill 'TERM', $pid if $rc != 0;
waitpid $pid, 0;

# ---------------------------------------------------------------------------
# Assertions
# ---------------------------------------------------------------------------
is($rc, 0, 'script exits 0');

my @lines = grep { /\S/ } split /\n/, $out;
is(scalar @lines, 1, 'emitted exactly one output row');

SKIP: {
    skip 'no output row', 3 unless @lines;

    my $csv = Text::CSV_XS->new({ binary => 1 });
    utf8::decode($lines[0]);
    $csv->parse($lines[0]) or die 'output parse failed: ' . $csv->error_diag;
    my @fields = $csv->fields;

    is(scalar @fields, 15, 'output has 15 columns (13 input + group + reason)');
    is($fields[13], 'engineering-technology',
        'group appended as col 14');
    is($fields[14], 'backend role with cafe vibe',
        'reason appended as col 15, unicode normalized to ASCII');
}

ok(-f $reqfile, 'mock received a request');

SKIP: {
    skip 'no captured request', 3 unless -f $reqfile;

    open my $rf, '<:encoding(UTF-8)', $reqfile or die $!;
    local $/; my $raw = <$rf>;
    close $rf;

    # Decode the captured raw JSON as UTF-8
    # Decode the captured raw JSON as UTF-8 (decoded string)
    my $sent = eval { JSON::PP->new->decode($raw) };
    is($@, '', 'request body is valid JSON') or skip 'request not JSON', 2;

    my $user = ($sent->{messages}[-1])->{content};
    like($user, qr/^Title: Senior Backend Engineer 🚀 München$/m,
        'sent correct title');
    like($user, qr/^Department: $/m,
        'sent correct (empty) department');
    like($user, qr/^Team: Backend$/m,
        'sent correct team');
}

done_testing;
