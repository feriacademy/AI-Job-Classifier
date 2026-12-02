package Cache;
use strict;
use warnings;

use DBI;
use Digest::SHA qw(sha1_hex);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use Encode qw(encode_utf8);
use POSIX qw(strftime);

sub new {
    my ($class, %opt) = @_;

    if (!defined $opt{path} || !length $opt{path}) {
        return bless { disabled => 1, cache => {} }, $class;
    }

    my $kind = $opt{kind} // 'dep';
    $kind =~ /^[a-z][a-z0-9_]{0,30}$/
        or die "Cache: invalid kind '$kind'\n";
    my $nkeys = $opt{nkeys} // 3;
    my $nvals = $opt{nvals} // 2;
    ($nkeys > 0 && $nvals > 0)
        or die "Cache: nkeys/nvals must be positive\n";

    for my $k (qw(model prompt_path prompt_hash examples_path examples_hash)) {
        die "Cache: $k required\n" unless defined $opt{$k} && length $opt{$k};
    }

    make_path(dirname($opt{path})) unless -d dirname($opt{path});

    my $dbh = DBI->connect("dbi:SQLite:dbname=$opt{path}", '', '', {
        RaiseError => 1, PrintError => 0, AutoCommit => 1, sqlite_unicode => 1,
    });
    $dbh->do('PRAGMA journal_mode=WAL');
    $dbh->do('PRAGMA synchronous=FULL');
    $dbh->do('PRAGMA busy_timeout=10000');
    $dbh->do('PRAGMA foreign_keys=ON');

    $dbh->do(q{
        CREATE TABLE IF NOT EXISTS namespaces (
            namespace     TEXT PRIMARY KEY,
            model         TEXT NOT NULL,
            prompt_path   TEXT NOT NULL,
            prompt_hash   TEXT NOT NULL,
            examples_path TEXT NOT NULL,
            examples_hash TEXT NOT NULL,
            created_at    TEXT NOT NULL
        )
    });
    $dbh->do(q{
        CREATE TABLE IF NOT EXISTS cache_kinds (
            kind  TEXT PRIMARY KEY,
            nkeys INTEGER NOT NULL,
            nvals INTEGER NOT NULL
        )
    });

    # Register/validate this kind's arity (idempotent).
    $dbh->prepare(
        'INSERT OR IGNORE INTO cache_kinds (kind, nkeys, nvals) VALUES (?,?,?)'
    )->execute($kind, $nkeys, $nvals);
    my ($ek, $ev) = @{ $dbh->selectrow_arrayref(
        'SELECT nkeys, nvals FROM cache_kinds WHERE kind = ?', undef, $kind) };
    die "Cache: kind '$kind' registered as ($ek,$ev) but got ($nkeys,$nvals)\n"
        unless $ek == $nkeys && $ev == $nvals;

    my $ktable = "cache_$kind";
    my @cols = (
        'namespace TEXT NOT NULL REFERENCES namespaces(namespace) ON DELETE CASCADE',
        'hash TEXT NOT NULL',
        (map { "k$_ TEXT NOT NULL" } 1 .. $nkeys),
        (map { "v$_ TEXT NOT NULL" } 1 .. $nvals),
        'PRIMARY KEY (namespace, hash)',
    );
    $dbh->do("CREATE TABLE IF NOT EXISTS $ktable (" . join(', ', @cols) . ')');

    my $ns = sha1_hex(join "\x1f",
        lc($opt{model}), $opt{prompt_hash}, $opt{examples_hash});

    my $self = bless {
        dbh           => $dbh,
        ns            => $ns,
        kind          => $kind,
        nkeys         => $nkeys,
        nvals         => $nvals,
        cache         => {},
        model         => $opt{model},
        prompt_path   => $opt{prompt_path},
        prompt_hash   => $opt{prompt_hash},
        examples_path => $opt{examples_path},
        examples_hash => $opt{examples_hash},
    }, $class;

    $self->_ensure_namespace;
    $self->_load;
    return $self;
}

sub namespace { $_[0]->{ns} // '' }

sub _ensure_namespace {
    my $self = shift;
    my $sth = $self->{dbh}->prepare('SELECT 1 FROM namespaces WHERE namespace = ?');
    $sth->execute($self->{ns});
    return if $sth->fetchrow_array;

    my $now = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime);
    $self->{dbh}->prepare(
        'INSERT INTO namespaces
         (namespace, model, prompt_path, prompt_hash, examples_path, examples_hash, created_at)
         VALUES (?,?,?,?,?,?,?)'
    )->execute(
        $self->{ns}, $self->{model},
        $self->{prompt_path}, $self->{prompt_hash},
        $self->{examples_path}, $self->{examples_hash}, $now,
    );
}

sub _load {
    my $self = shift;
    my $vcols = join ', ', map { "v$_" } 1 .. $self->{nvals};
    my $sth = $self->{dbh}->prepare(
        "SELECT hash, $vcols FROM cache_$self->{kind} WHERE namespace = ?");
    $sth->execute($self->{ns});
    while (my $r = $sth->fetchrow_arrayref) {
        my ($h, @v) = @$r;
        $self->{cache}{$h} = \@v;
    }
}

sub _norm {
    my $s = shift // '';
    $s = lc $s;
    $s =~ s/[^a-z\s]/ /g;
    $s =~ s/^\s+|\s+$//g;
    $s =~ s/\s+/-/g;
    return $s;
}

sub _hash {
    shift;   # drop $self
    return sha1_hex(join "\x1f", map { encode_utf8(_norm($_)) } @_);
}

sub get {
    my ($self, @keys) = @_;
    return undef if $self->{disabled};
    die "Cache::get: expected $self->{nkeys} keys, got " . scalar(@keys) . "\n"
        unless @keys == $self->{nkeys};
    return $self->{cache}{ $self->_hash(@keys) };
}

sub set {
    my ($self, @args) = @_;
    return if $self->{disabled};
    my $expected = $self->{nkeys} + $self->{nvals};
    die "Cache::set: expected $expected args, got " . scalar(@args) . "\n"
        unless @args == $expected;

    my @keys = @args[ 0 .. $self->{nkeys} - 1 ];
    my @vals = @args[ $self->{nkeys} .. $#args ];
    my $h = $self->_hash(@keys);

    my @cols = ('namespace', 'hash',
                (map { "k$_" } 1 .. $self->{nkeys}),
                (map { "v$_" } 1 .. $self->{nvals}));
    my $sql = "INSERT OR REPLACE INTO cache_$self->{kind} ("
            . join(', ', @cols) . ') VALUES ('
            . join(', ', ('?') x @cols) . ')';
    $self->{dbh}->prepare($sql)->execute($self->{ns}, $h, @keys, @vals);

    $self->{cache}{$h} = \@vals;
}

sub DESTROY {
    my $self = shift;
    return if $self->{disabled};
    $self->{dbh}->disconnect if $self->{dbh};
}

1;
