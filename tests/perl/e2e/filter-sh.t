#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use Cwd qw(abs_path);
use JSON::PP qw(encode_json);
use Encode qw(encode);
use Time::HiRes qw(time);
use POSIX qw(WNOHANG);
use HTTP::Daemon;
use HTTP::Response;
use Text::CSV_XS;

# Number of columns parse-location.pl appends. Adjust if that changes.
my $LOC_COLS = 2;

my $root = abs_path("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir      = tempdir(CLEANUP => 1);
my $data_dir = "$dir/data";
my $infile   = "$dir/in.csv";
my $errout   = "$dir/stderr.txt";
my $reqlog   = "$dir/requests.log";
mkdir $data_dir or die "mkdir $data_dir: $!";

sub _write {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print $fh $content;
    close $fh;
}

_write("$data_dir/departments.json",   encode_json({
    'Engineering & Technology'  => [ 'Engineering', 'Backend', 'Développement logiciel' ],
    'Sales, GTM & Partnerships' => [ 'Sales' ],
}));
_write("$data_dir/dep-defenition.json", encode_json({
    'Engineering & Technology'  => 'software, data, platform',
    'Sales, GTM & Partnerships' => 'revenue',
}));
_write("$data_dir/dep-examples-v1.json", encode_json([]));
_write("$data_dir/dep-prompt-v2.md",     "Classify the job.\n");

# Minimal wp-world.json for parse-location.pl.
_write("$data_dir/wp-base-world-53.json", encode_json({
    'world'   => { slugs => [ 'world'   ] },
    'germany' => { slugs => [ 'germany' ] },
    'united-states'  => { slugs => [ 'united-states' ] }
}));

my @rows = (
    [ 'A1', 'Engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'A2', 'Sales',       'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'A3', 'engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'B1', '',            'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'B2', '',            'Remote',        '2026-11-01T00:00:00+00:00' ],
    [ 'B3', '',            'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'E1', 'Engineering', 'München, Germany', '2026-11-01T00:00:00+00:00' ],
    [ 'E2', 'Développement logiciel', 'Köln, Germany', '2026-11-01T00:00:00+00:00' ],
    [ 'C1', 'Engineering', 'United States', '2026-11-01T00:00:00+00:00' ],
    [ 'D1', 'Engineering', 'Germany',       '2020-01-01T00:00:00+00:00' ],
);

open my $fh, '>:encoding(UTF-8)', $infile or die "infile: $!";
print $fh "ats,company,id,title,department,team,employmentType,location,isRemote,workplaceType,publishedAt,jobUrl,matched\n";
for my $r (@rows) {
    my ($id, $dep, $loc, $ts) = @$r;
    my $title = ($id eq 'E1') ? 'Software Engineer München 🚀' : "Title for $id";
    # Quote any field containing a comma so Text::CSV_XS keeps it as one cell.
    $loc = qq{"$loc"} if $loc =~ /,/;
    print $fh join(',',
        'ats', 'Acme', $id,
        $title, $dep, 'Backend',
        'ft', $loc, 'false', 'onsite',
        $ts, 'http://x', '1',
    ), "\n";
}
close $fh;

my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
    or plan skip_all => 'cannot bind HTTP::Daemon';
my $ollama_url = $daemon->url . 'api/chat';

my @responses = (
    { group => 'engineering-technology', reason => 'backend role — café München 🚀' },
    { group => 'engineering-technology', reason => 'backend role' },
    { group => 'sales-gtm-partnerships', reason => 'sales role'   },
);

my $pid = fork;
die "fork: $!" unless defined $pid;
if ($pid == 0) {
    local $SIG{ALRM} = sub { exit 1 };
    alarm 15;
    open my $log, '>>', $reqlog or exit 1;
    for my $resp (@responses) {
        my $conn = $daemon->accept or exit 1;
        my $req  = $conn->get_request or exit 1;
        print $log $req->content, "\n---\n";
        my $body = encode('UTF-8', JSON::PP->new->ascii(0)->encode({
            message => { content => JSON::PP->new->ascii(0)->encode($resp) },
        }));
        $conn->send_response(HTTP::Response->new(
            200, 'OK', ['Content-Type' => 'application/json; charset=utf-8'], $body,
        ));
        $conn->close;
    }
    close $log;
    exit 0;
}
END { kill 'TERM', $pid if $pid && $pid > 0 }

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

my $t0 = time;
my $out = qx{DATA_DIR=$data_dir OLLAMA_URL=$ollama_url bash bin/filter.sh --header < $infile 2>$errout};
my $rc  = $? >> 8;
utf8::decode($out);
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

is($rc, 0, 'filter.sh exits 0');
cmp_ok($elapsed, '<', 30, "completes in under 30s (took ${elapsed}s)");

my $calls = 0;
if (-f $reqlog) {
    open my $rl, '<', $reqlog or die $!;
    local $/; $calls = () = (<$rl> =~ /^---$/mg);
    close $rl;
}
is($calls, 3, 'mock was called exactly 3 times (B1, B2, B3 reached the LLM)');

my @lines = grep { /\S/ } split /\n/, $out;
is(scalar @lines, 6, 'emitted 6 rows (A1, A3, E1, E2 from branch 1; B1, B2 from branch 2)');

my @ids = map { (split /,/, $_)[2] } @lines;
is_deeply(\@ids, [qw(A1 A3 E1 E2 B1 B2)],
    'branch1 rows first (A1, A3, E1, E2), then branch2 rows (B1, B2)');

# Parse each row with Text::CSV_XS so quoting doesn't confuse us.
my %row;
my $csv = Text::CSV_XS->new({ binary => 1 });
for my $l (@lines) {
    $csv->parse($l) or die "parse: " . $csv->error_diag;
    my @f = $csv->fields;
    $row{ $f[2] } = \@f;
}

diag("A1 cols=" . scalar(@{ $row{A1} }) . " B1 cols=" . scalar(@{ $row{B1} })) unless $row{B1};

is(scalar @{ $row{A1} }, 13 + $LOC_COLS, 'A1: input cols + loc cols (branch 1)');
is(scalar @{ $row{A3} }, 13 + $LOC_COLS, 'A3: input cols + loc cols (branch 1)');
is(scalar @{ $row{B1} }, 13 + $LOC_COLS + 2, 'B1: + loc cols + group+reason (branch 2)');
is(scalar @{ $row{B2} }, 13 + $LOC_COLS + 2, 'B2: + loc cols + group+reason (branch 2)');

# Group is appended just before the last column (reason).
my $grp_idx = 13 + $LOC_COLS;
for my $id (qw(B1 B2)) {
    is($row{$id}[$grp_idx], 'engineering-technology',
       "$id: group = engineering-technology");
}

# Unicode end-to-end: wide chars survive CSV round-trips unmodified.
SKIP: {
    skip 'no E1/E2 rows', 7 unless $row{E1} && $row{E2};
    is(scalar @{ $row{E1} }, 13 + $LOC_COLS, 'E1: input cols + loc cols');
    is($row{E1}[3], 'Software Engineer München 🚀',
        'E1: unicode title preserved verbatim');
    is($row{E1}[13], 'germany',
        'E1: München, Germany resolves to location slug germany (unicode slugified)');

    is(scalar @{ $row{E2} }, 13 + $LOC_COLS, 'E2: input cols + loc cols');
    is($row{E2}[4], 'Développement logiciel',
        'E2: unicode department preserved verbatim');
    is($row{E2}[13], 'germany',
        'E2: Köln, Germany resolves to location slug germany (unicode slugified)');

    is($row{B1}[16], 'backend role cafe munchen',
        'B1: unicode reason from LLM normalized to ASCII');
}

unlike($out, qr/^[^\n]*,\Q$_\E,/m, "no stray row $_") for qw(A2 B3 C1 D1);

done_testing;
