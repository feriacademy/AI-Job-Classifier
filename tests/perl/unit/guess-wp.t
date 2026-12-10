#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use Cwd qw(abs_path realpath);
use JSON::PP qw(encode_json decode_json);
use Encode qw(encode);
use POSIX qw(WNOHANG);
use Time::HiRes qw(time);
use HTTP::Daemon;
use HTTP::Response;
use Text::CSV_XS;
use Data::Dumper;

my $root = realpath("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir = tempdir(CLEANUP => 1);
my ($examples, $workplace, $prompt, $infile, $cachedb, $errfile)
    = map { "$dir/$_" } qw(examples.json workplace.json prompt.md in.csv cache.db err.txt);

sub _write {
    my ($p, $c) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print $fh $c; close $fh;
}

_write($examples, encode_json([]));
_write($prompt,   "Determine where applicants must be located.\n");
_write($workplace, encode_json({
    arrangements => [ 'remote', 'hybrid', 'onsite', 'unknown' ],
    scopes => {
        worldwide => { description => 'open anywhere' },
        region    => { description => 'limited to a region' },
        countries => { description => 'specific countries' },
        unknown   => { description => 'not enough info' },
    },
    regions   => { Global => 'x', EMEA => 'x', Europe => 'x', EU => 'x',
                   DACH => 'x', APAC => 'x', AMER => 'x' },
    countries => {
        DE => { name => 'Germany',        aliases => [] },
        US => { name => 'United States',  aliases => [] },
        FR => { name => 'France',         aliases => [] },
    },
}));

# 4 columns: title, location, isRemote, workplaceType
open my $infh, '>:encoding(UTF-8)', $infile or die $!;
print $infh "Backend Eng Zürich,Berlin,true,Remote\n";
close $infh;

# Mock Ollama — serves fixed replies, one per request.
my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
    or plan skip_all => 'cannot bind HTTP::Daemon';
my $url = $daemon->url . 'api/chat';

my @responses = (
    # Run 1: valid DE classification
    { arrangement => 'remote', scope => 'countries',
      countries => ['DE'], regions => [], reason => 'Zürich in Switzerland 🇨🇭' },
    # Run 3 (invalid-ISO sanitization): XX is unknown to workplace.json
    { arrangement => 'remote', scope => 'countries',
      countries => ['XX','DE'], regions => [], reason => 'DE + junk' },
);
my $EXPECTED = scalar @responses;

my $pid = fork;
die "fork: $!" unless defined $pid;
if ($pid == 0) {
    local $SIG{ALRM} = sub { exit 1 };
    alarm 30;
    for (1 .. $EXPECTED) {
        my $c = $daemon->accept or exit 1;
        $c->get_request or exit 1;
        my $resp = shift @responses;
        # Literal UTF-8 (not \u-escaped) + charset header: what a real Ollama
        # reply looks like once LWP hands the script decoded character strings.
        my $body = encode('UTF-8', JSON::PP->new->ascii(0)->encode({
            message => { content => JSON::PP->new->ascii(0)->encode($resp) },
        }));
        $c->send_response(HTTP::Response->new(
            200, 'OK', ['Content-Type' => 'application/json; charset=utf-8'], $body));
        $c->close;
    }
    exit 0;
}
END { kill 'TERM', $pid if $pid && $pid > 0 }

sub run_script {
    my ($model) = @_;
    unlink $errfile;
    my $cmd = "perl src/perl/guess-wp.pl -db $cachedb "
            . "-url $url -m $model -e $examples -w $workplace -p $prompt "
            . "-tc 1 -lc 2 -rc 3 -wc 4 < $infile 2>$errfile";
    my $out = qx{$cmd};
    my $rc  = $? >> 8;
    if ($rc != 0 && -s $errfile) {
        open my $ef, '<', $errfile or die $!;
        local $/; diag("script stderr:\n" . <$ef>);
        close $ef;
    }
    return ($rc, $out);
}

sub parse_row {
    my ($line) = @_;
    my $csv = Text::CSV_XS->new({ binary => 1 });
    $csv->parse($line) or die "parse: " . $csv->error_diag;
    return $csv->fields;
}

# --- Run 1: cache miss, valid DE output -----------------------------
my ($rc1, $out1) = run_script('mock:1');
is($rc1, 0, 'run 1: exits 0');
my @lines1 = grep { /\S/ } split /\n/, $out1;
is(scalar @lines1, 1, 'run 1: one output row');
my @f1 = parse_row($lines1[0]);
is(scalar @f1, 9, 'run 1: 9 cols (4 input + 5 classified)');
is($f1[4],  'remote',     'run 1: arrangement');
is($f1[5],  'countries',  'run 1: scope');
is($f1[6],  'DE',         'run 1: countries');
is($f1[7],  '',           'run 1: regions empty');
is($f1[8],  'zurich in switzerland',
    'run 1: reason, unicode normalized to ASCII');

# --- Run 2: cache hit, model not called -----------------------------
my ($rc2, $out2) = run_script('mock:1');
is($rc2, 0, 'run 2: exits 0');
is($out2, $out1, 'run 2: byte-identical (cache hit, mock not called)');

# --- Run 3: model returns invalid ISO code -> sanitized -------------
my ($rc3, $out3) = run_script('mock:2');
is($rc3, 0, 'run 3: exits 0');
my @lines3 = grep { /\S/ } split /\n/, $out3;
my @f3 = parse_row($lines3[0]);
is($f3[6], 'DE', 'run 3: unknown ISO code XX filtered out');

# Reap the mock. Expected exactly 2 requests consumed.
my $deadline = time + 5;
1 while waitpid($pid, WNOHANG) == 0 && time < $deadline;
kill 'KILL', $pid;
waitpid($pid, 0);

done_testing;
