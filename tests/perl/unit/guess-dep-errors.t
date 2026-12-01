#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use Cwd qw(abs_path);
use JSON::PP qw(encode_json);
use Time::HiRes qw(time);
use POSIX qw(WNOHANG);
use HTTP::Daemon;
use HTTP::Response;

my $root = abs_path("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir = tempdir(CLEANUP => 1);
my ($examples, $depdef, $prompt, $infile)
    = map { "$dir/$_" } qw(examples.json dep.json prompt.md in.csv);

sub _write {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print $fh $content;
    close $fh;
}

_write($examples, encode_json([]));
_write($depdef,   encode_json({ 'Engineering & Technology' => 'software, data, platform' }));
_write($prompt,   "Classify the job.\n");

my $original_row = join(',',
    'ats', 'Acme', '42',
    'Senior Backend Engineer', '', 'Backend',
    'ft', 'Berlin', 'false', 'onsite',
    '2026-11-01T00:00:00+00:00', 'http://x', '1',
);
_write($infile, "$original_row\n");

# Run guess-dep.pl against one mocked Ollama reply. Return (rc, stdout, stderr).
sub run_one {
    my ($code, $body) = @_;
    my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
        or die "daemon: $!";
    my $url = $daemon->url . 'api/chat';

    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ($pid == 0) {
        local $SIG{ALRM} = sub { exit 1 };
        alarm 15;
        my $conn = $daemon->accept or exit 1;
        my $req  = $conn->get_request or exit 1;
        $conn->send_response(HTTP::Response->new(
            $code, 'Status', ['Content-Type' => 'application/json'], $body,
        ));
        $conn->close;
        exit 0;
    }

    my $errfile = "$dir/err.txt";
    unlink $errfile;
    my $out = qx{perl src/perl/guess-dep.pl -url $url -m mock -e $examples -d $depdef -p $prompt -tc 4 -dc 5 -rc 6 < $infile 2>$errfile};
    my $rc = $? >> 8;

    my $err = '';
    if (-f $errfile) {
        open my $ef, '<', $errfile or die;
        local $/; $err = <$ef>;
        close $ef;
    }

    my $deadline = time + 3;
    my $reaped = 0;
    while (time < $deadline) {
        my $got = waitpid($pid, WNOHANG);
        if ($got == $pid || $got == -1) { $reaped = 1; last; }
        select undef, undef, undef, 0.1;
    }
    unless ($reaped) { kill 'KILL', $pid; waitpid($pid, 0); }

    return ($rc, $out, $err);
}

# (label, HTTP status, response body, stderr regex)
my @cases = (
    [ 'non-200 response',       500, 'internal error',
        qr/Ollama request failed/ ],
    [ 'ollama root not hash',   200, '[1,2,3]',
        qr/Ollama result is not a hash/ ],
    [ 'no message.content',     200, '{}',
        qr/Ollama returned no message content/ ],
    [ 'content not JSON',       200, encode_json({ message => { content => 'not json' } }),
        qr/Result JSON decode error/ ],
    [ 'result not a hash',      200, encode_json({ message => { content => encode_json([1,2]) } }),
        qr/Result is not a hash/ ],
    [ 'unknown group',          200, encode_json({ message => { content => encode_json({ group => 'nonsense', reason => 'x' }) } }),
        qr/unknown group/ ],
    [ 'empty reason',           200, encode_json({ message => { content => encode_json({ group => 'engineering-technology', reason => '' }) } }),
        qr/empty reason/ ],
);

for my $c (@cases) {
    my ($name, $code, $body, $err_re) = @$c;
    my ($rc, $out, $err) = run_one($code, $body);

    is($rc, 0, "$name: batch continues (die caught by eval)");
    like($err, $err_re, "$name: stderr matches $err_re");

    my @lines = grep { /\S/ } split /\n/, $out;
    is(scalar @lines, 1, "$name: exactly one row emitted");
    is($lines[0], $original_row,
        "$name: row passed through unchanged (13 cols, no group+reason appended)");
}

done_testing;
