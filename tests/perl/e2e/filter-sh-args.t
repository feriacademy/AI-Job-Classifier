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
use Text::CSV_XS;

my $LOC_COLS = 2;

my $root = abs_path("$FindBin::Bin/../../..");
chdir $root or die "chdir $root: $!";

my $dir      = tempdir(CLEANUP => 1);
my $data_dir = "$dir/data";
my $infile   = "$dir/in.csv";
mkdir $data_dir or die "mkdir: $!";

sub _write {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print $fh $content; close $fh;
}

_write("$data_dir/departments.json", encode_json({
    'Engineering & Technology'  => [ 'Engineering', 'Backend' ],
    'Sales, GTM & Partnerships' => [ 'Sales' ],
}));
_write("$data_dir/dep-defenition.json", encode_json({
    'Engineering & Technology'  => 'software, data, platform',
    'Sales, GTM & Partnerships' => 'revenue',
}));
_write("$data_dir/dep-examples-v1.json", encode_json([]));
_write("$data_dir/dep-prompt-v2.md",     "Classify the job.\n");
_write("$data_dir/wp-base-world-53.json", encode_json({
    world   => { slugs => [ 'world'   ] },
    germany => { slugs => [ 'germany' ] },
    remote  => { slugs => [ 'world', 'remote' ] },
}));

my @fixture_rows = (
    [ 'A1', 'Engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'A3', 'engineering', 'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'B1', '',            'Germany',       '2026-11-01T00:00:00+00:00' ],
    [ 'B2', '',            'Remote',        '2026-11-01T00:00:00+00:00' ],
);
_write($infile, "ats,company,id,title,department,team,employmentType,location,isRemote,workplaceType,publishedAt,jobUrl,matched\n"
    . join("\n", map {
        join(',', 'ats', 'Acme', $_->[0],
                  'Title for ' . $_->[0], $_->[1], 'Backend',
                  'ft', $_->[2], 'false', 'onsite', $_->[3], 'http://x', '1')
    } @fixture_rows) . "\n");

sub run_filter_sh {
    my ($args, $responses) = @_;
    my $pid;
    my $env = { DATA_DIR => $data_dir };

    if ($responses) {
        my $daemon = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => 0)
            or die "daemon: $!";
        $env->{OLLAMA_URL} = $daemon->url . 'api/chat';
        my $EXPECTED = scalar @$responses;
        $pid = fork; die "fork: $!" unless defined $pid;
        if ($pid == 0) {
            local $SIG{ALRM} = sub { exit 1 };
            alarm 15;
            for (1 .. $EXPECTED) {
                my $c = $daemon->accept or exit 1;
                $c->get_request or exit 1;
                my $resp = shift @$responses;
                my $body = encode_json({ message => { content => encode_json($resp) } });
                $c->send_response(HTTP::Response->new(
                    200, 'OK', ['Content-Type' => 'application/json'], $body));
                $c->close;
            }
            exit 0;
        }
    }

    my $errfile = "$dir/err.$$.txt";
    unlink $errfile;
    my $envstr = join(' ', map { "$_=$env->{$_}" } sort keys %$env);
    my $out = qx{$envstr bash bin/filter.sh $args < $infile 2>$errfile};
    my $rc = $? >> 8;

    my $err = '';
    if (-f $errfile) {
        open my $ef, '<', $errfile or die;
        local $/; $err = <$ef>; close $ef;
    }

    if ($pid) {
        my $deadline = time + 3; my $reaped = 0;
        while (time < $deadline) {
            my $g = waitpid($pid, WNOHANG);
            if ($g == $pid || $g == -1) { $reaped = 1; last; }
            select undef, undef, undef, 0.1;
        }
        unless ($reaped) { kill 'KILL', $pid; waitpid($pid, 0); }
    }
    return ($rc, $out, $err);
}

sub ids_of {
    my ($out) = @_;
    return map { (split /,/)[2] } grep { /\S/ } split /\n/, $out;
}

# --- Case 1: valid custom args --------------------------------------
my ($rc1, $out1) = run_filter_sh(
    "--header --days=180 --loc='germany|world' --dep='Engineering & Technology'",
    [ { group => 'engineering-technology', reason => 'backend' },
      { group => 'engineering-technology', reason => 'backend' } ],
);
is($rc1, 0, 'custom args: exits 0');
is_deeply([ ids_of($out1) ], [qw(A1 A3 B1 B2)],
          'custom args: same 4 rows as default run');

# --- Case 2: slug form ----------------------------------------------
my ($rc2, $out2) = run_filter_sh(
    "--header --days=180 --loc='germany' --dep='engineering-technology'",
    [ { group => 'engineering-technology', reason => 'backend' },
      { group => 'engineering-technology', reason => 'backend' } ],
);
is($rc2, 0, 'slug form: exits 0');
is_deeply([ ids_of($out2) ], [qw(A1 A3 B1 B2)],
          'slug form: same rows as display-name form');

# --- Case 3: unknown department -------------------------------------
my ($rc3, undef, $err3) = run_filter_sh("--header --dep='Enginering'");
is($rc3, 2, 'bad department: exits 2');
like($err3, qr/not found in/,        'bad department: explains the problem');
like($err3, qr/available groups:/,   'bad department: lists valid groups');

# --- Case 4: non-integer days ---------------------------------------
my ($rc4, undef, $err4) = run_filter_sh("--header --days='abc'");
is($rc4, 2, 'bad days: exits 2');
like($err4, qr/days must be a positive integer/, 'bad days: explains the problem');

done_testing;
