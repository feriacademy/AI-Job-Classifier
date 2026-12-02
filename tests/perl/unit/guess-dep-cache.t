#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use Cwd qw(abs_path);
use JSON::PP qw(encode_json);
use POSIX qw(WNOHANG);
use Time::HiRes qw(time);
use HTTP::Daemon;
use HTTP::Response;

my $root = abs_path("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir = tempdir(CLEANUP => 1);
my ($examples, $depdef, $prompt, $infile, $cachedb, $errfile, $reqlog)
    = map { "$dir/$_" } qw(examples.json dep.json prompt.md in.csv cache.db err.txt req.log);

sub _write {
    my ($p, $c) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print $fh $c; close $fh;
}

_write($examples, encode_json([]));
_write($depdef,   encode_json({ 'Engineering & Technology' => 'software, data' }));
_write($prompt,   "Classify the job.\n");
_write($infile, join(',', 'ats','Acme','1','Backend Eng','','Team',
                            'ft','Berlin','false','onsite',
                            '2026-11-01T00:00:00+00:00','u','1') . "\n");
_write($reqlog, '');

# --- Mock Ollama: accept-loop, log each request, reply with fixed group ---
my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
    or plan skip_all => 'cannot bind HTTP::Daemon';
my $url = $daemon->url . 'api/chat';

my $EXPECTED = 2;   # run 1 (miss) + run 3 (miss); run 2 is a cache hit

my $pid = fork;
die "fork: $!" unless defined $pid;
if ($pid == 0) {
    local $SIG{ALRM} = sub { exit 1 };
    alarm 30;
    open my $log, '>>', $reqlog or exit 1;
    for (1 .. $EXPECTED) {
        my $conn = $daemon->accept or exit 1;
        my $req  = $conn->get_request or exit 1;
        print $log "REQ\n"; $log->flush;
        my $body = encode_json({ message => { content => encode_json({
            group => 'engineering-technology', reason => 'mock',
        }) } });
        $conn->send_response(HTTP::Response->new(
            200, 'OK', ['Content-Type' => 'application/json'], $body));
        $conn->close;
    }
    exit 0;
}
END { kill 'TERM', $pid if $pid && $pid > 0 }

sub count_requests {
    open my $fh, '<', $reqlog or return 0;
    local $/; my $s = <$fh>; close $fh;
    return scalar(() = $s =~ /^REQ$/mg);
}

sub run_script {
    my ($model) = @_;
    unlink $errfile;
	my $cmd = "perl src/perl/guess-dep.pl -db $cachedb "
		    . "-url $url -m $model -e $examples -d $depdef -p $prompt "
		    . "-tc 4 -dc 5 -rc 6 < $infile 2>$errfile";
    my $out = qx{$cmd};
    my $rc  = $? >> 8;
    if ($rc != 0 && -s $errfile) {
        open my $ef, '<', $errfile or die $!;
        local $/; diag("script stderr:\n" . <$ef>);
        close $ef;
    }
    return ($rc, $out);
}

# --- Run 1: cache miss, LLM called once ------------------------------
my $before = count_requests();
my ($rc1, $out1) = run_script('mock:1');
my $after  = count_requests();

is($rc1, 0,                         'run 1: exits 0');
is($after - $before, 1,             'run 1: LLM called exactly once (cache miss)');
ok(-e $cachedb,                     'run 1: cache DB created');
like($out1, qr/engineering-technology/, 'run 1: output contains group');

# --- Run 2: same config, cache hit, LLM not called -------------------
$before = count_requests();
my ($rc2, $out2) = run_script('mock:1');
$after  = count_requests();

is($rc2, 0,                         'run 2: exits 0');
is($after - $before, 0,             'run 2: cache hit, LLM not called');
is($out2, $out1,                    'run 2: byte-identical output');

# --- Run 3: different model, new namespace, LLM called again ---------
$before = count_requests();
my ($rc3, $out3) = run_script('mock:2');
$after  = count_requests();

is($rc3, 0,                         'run 3 (new model): exits 0');
is($after - $before, 1,             'run 3 (new model): cache miss, LLM called once');

# was: kill 'TERM', $pid; waitpid($pid, 0);
my $deadline = time + 5;
1 while waitpid($pid, WNOHANG) == 0 && time < $deadline;
kill 'KILL', $pid;
waitpid($pid, 0);

done_testing;
