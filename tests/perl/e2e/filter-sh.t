#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use Cwd qw(abs_path);
use JSON::PP qw(encode_json);
use Time::HiRes qw(time);
use HTTP::Daemon;
use HTTP::Response;

# ---------------------------------------------------------------------------
# Run from repo root regardless of where `prove` was invoked.
# ---------------------------------------------------------------------------
my $root = abs_path("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir      = tempdir(CLEANUP => 1);
my $data_dir = "$dir/data";
my $infile   = "$dir/in.csv";
my $errout   = "$dir/stderr.txt";
my $reqlog   = "$dir/requests.log";
mkdir $data_dir or die "mkdir $data_dir: $!";

# ---------------------------------------------------------------------------
# Hermetic fixtures — no dependency on real data/.
# ---------------------------------------------------------------------------
my %departments = (
    'Engineering & Technology'  => [ 'Engineering', 'Backend' ],
    'Sales, GTM & Partnerships' => [ 'Sales' ],
);
my %depdef = (
    'Engineering & Technology'  => 'software, data, platform',
    'Sales, GTM & Partnerships' => 'revenue',
);

sub _write {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print $fh $content;
    close $fh;
}

_write("$data_dir/departments.json",         encode_json(\%departments));
_write("$data_dir/dep-defenition.json",      encode_json(\%depdef));
_write("$data_dir/department-examples.json", encode_json([]));
_write("$data_dir/department-v2.md",         "Classify the job.\n");

# ---------------------------------------------------------------------------
# Fixture CSV: 8 rows, one per fate.
# ---------------------------------------------------------------------------
my @rows = (
    [ 'A1', 'Engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],  # b1 keep
    [ 'A2', 'Sales',       'Germany',       '2026-11-01T00:00:00+00:00' ],  # b1 drop (wrong dept)
    [ 'A3', 'engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],  # b1 keep (case-insensitive)
    [ 'B1', '',            'Germany',       '2026-11-01T00:00:00+00:00' ],  # b2 keep (LLM: Eng)
    [ 'B2', '',            'Remote',        '2026-11-01T00:00:00+00:00' ],  # b2 keep (LLM: Eng)
    [ 'B3', '',            'Germany',       '2026-11-01T00:00:00+00:00' ],  # b2 drop (LLM: Sales)
    [ 'C1', 'Engineering', 'United States', '2026-11-01T00:00:00+00:00' ],  # loc drop
    [ 'D1', 'Engineering', 'Germany',       '2020-01-01T00:00:00+00:00' ],  # time drop
);

open my $fh, '>', $infile or die "infile: $!";
for my $r (@rows) {
    my ($id, $dep, $loc, $ts) = @$r;
    print $fh join(',',
        'ats', 'Acme', $id,
        "Title for $id", $dep, 'Backend',
        'ft', $loc, 'false', 'onsite',
        $ts, 'http://x', '1',
    ), "\n";
}
close $fh;

# ---------------------------------------------------------------------------
# Mock Ollama on an ephemeral port. Each request is appended to $reqlog so
# the parent can assert how many calls actually happened.
# ---------------------------------------------------------------------------
my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
    or plan skip_all => 'cannot bind HTTP::Daemon';
my $ollama_url = $daemon->url . 'api/chat';

my @responses = (
    { group => 'engineering-technology', reason => 'backend role' },
    { group => 'engineering-technology', reason => 'backend role' },
    { group => 'sales-gtm-partnerships', reason => 'sales role'   },
);

my $pid = fork;
die "fork: $!" unless defined $pid;

if ($pid == 0) {
    # ----- child: serve @responses in order, log each, exit -----
    local $SIG{ALRM} = sub { exit 1 };
    alarm 15;

    open my $log, '>>', $reqlog or exit 1;

    for my $resp (@responses) {
        my $conn = $daemon->accept or exit 1;
        my $req  = $conn->get_request or exit 1;

        print $log $req->content, "\n---\n";

        my $body = encode_json({ message => { content => encode_json($resp) } });
        $conn->send_response(HTTP::Response->new(
            200, 'OK', ['Content-Type' => 'application/json'], $body,
        ));
        $conn->close;
    }
    close $log;
    exit 0;
}

END { kill 'TERM', $pid if $pid && $pid > 0 }

# ---------------------------------------------------------------------------
# Helper: reap the mock without blocking forever.
# ---------------------------------------------------------------------------
sub reap_with_timeout {
    my ($pid, $seconds) = @_;
    my $deadline = time + $seconds;
    while (time < $deadline) {
        my $got = waitpid($pid, WNOHANG);
        return $got if $got == $pid || $got == -1;
        select undef, undef, undef, 0.2;
    }
    kill 'KILL', $pid;
    waitpid($pid, 0);
    return -1;
}

# ---------------------------------------------------------------------------
# Invoke filter.sh with env overrides — no dependency on real data/ or Ollama.
# ---------------------------------------------------------------------------
my $t0 = time;
my $out = qx{DATA_DIR=$data_dir OLLAMA_URL=$ollama_url bash bin/filter.sh < $infile 2>$errout};
my $rc  = $? >> 8;
my $elapsed = time - $t0;

if ($rc != 0 && -s $errout) {
    open my $eh, '<', $errout or die $!;
    local $/; diag("filter.sh stderr:\n" . <$eh>);
    close $eh;
}

my $mock_status;
if ($rc != 0 || $out !~ /\S/) {
    kill 'TERM', $pid;
    $mock_status = reap_with_timeout($pid, 3);
} else {
    $mock_status = reap_with_timeout($pid, 15);
}

# ---------------------------------------------------------------------------
# Assertions
# ---------------------------------------------------------------------------
is($rc, 0, 'filter.sh exits 0');
cmp_ok($elapsed, '<', 30, "completes in under 30s (took ${elapsed}s)");

# Mock must have been called 3 times (B1, B2, B3). Anything else means the
# pipeline dropped rows before branch 2, or reordered them.
my $calls = 0;
if (-f $reqlog) {
    open my $rl, '<', $reqlog or die $!;
    local $/; $calls = () = (<$rl> =~ /^---$/mg);
    close $rl;
}
is($calls, 3, 'mock was called exactly 3 times (B1, B2, B3 reached the LLM)');

my @lines = grep { /\S/ } split /\n/, $out;
is(scalar @lines, 4, 'emitted 4 rows (A1, A3 from branch 1; B1, B2 from branch 2)');

my @ids = map { (split /,/, $_)[2] } @lines;
is_deeply(\@ids, [qw(A1 A3 B1 B2)],
    'branch1 rows first (A1, A3), then branch2 rows (B1, B2)');

my %by_id = map { (split /,/, $_)[2] => $_ } @lines;

is(scalar(split /,/, $by_id{A1}), 13, 'A1: 13 cols (branch 1 output)');
is(scalar(split /,/, $by_id{A3}), 13, 'A3: 13 cols (branch 1 output)');
is(scalar(split /,/, $by_id{B1}), 15, 'B1: 15 cols (branch 2, group+reason appended)');
is(scalar(split /,/, $by_id{B2}), 15, 'B2: 15 cols (branch 2, group+reason appended)');

for my $id (qw(B1 B2)) {
    my @f = split /,/, $by_id{$id};
    is($f[13], 'engineering-technology', "$id: group = engineering-technology");
}

unlike($out, qr/^[^\n]*,\Q$_\E,/m, "no stray row $_") for qw(A2 B3 C1 D1);

done_testing;
