package DepCache;
use strict;
use warnings;

use DBI;
use Digest::SHA qw(sha1_hex);
use File::Basename qw(dirname basename);
use File::Path qw(make_path);
use Encode qw(encode_utf8);
use POSIX qw(strftime);

sub new {
    my ($class, %opt) = @_;

    # No path -> disabled cache: get() is undef, set() is a no-op.
    if (!defined $opt{path} || !length $opt{path}) {
        return bless { disabled => 1, cache => {} }, $class;
    }

    for my $k (qw(path model prompt_path prompt_hash examples_path examples_hash)) {
        die "DepCache: $k required\n" unless defined $opt{$k} && length $opt{$k};
    }

    make_path(dirname($opt{path})) unless -d dirname($opt{path});

    my $dbh = DBI->connect("dbi:SQLite:dbname=$opt{path}", '', '', {
        RaiseError => 1, PrintError => 0, AutoCommit => 1, sqlite_unicode => 1,
    });
    $dbh->do("PRAGMA journal_mode=WAL");
    $dbh->do("PRAGMA synchronous=FULL");
    $dbh->do("PRAGMA busy_timeout=10000");
    $dbh->do("PRAGMA foreign_keys=ON");

    $dbh->do(q{
        CREATE TABLE IF NOT EXISTS namespaces (
            namespace     TEXT PRIMARY KEY,
            label         TEXT NOT NULL UNIQUE,
            model         TEXT NOT NULL,
            prompt_path   TEXT NOT NULL,
            prompt_hash   TEXT NOT NULL,
            examples_path TEXT NOT NULL,
            examples_hash TEXT NOT NULL,
            created_at    TEXT NOT NULL
        )
    });
    $dbh->do(q{
        CREATE TABLE IF NOT EXISTS cache (
            namespace TEXT NOT NULL REFERENCES namespaces(namespace) ON DELETE CASCADE,
            hash      TEXT NOT NULL,
            title     TEXT NOT NULL,
            dept      TEXT NOT NULL,
            team      TEXT NOT NULL,
            grp       TEXT NOT NULL,
            reason    TEXT NOT NULL,
            PRIMARY KEY (namespace, hash)
        )
    });

    # Namespace PK = sha1(normalized_model | prompt_hash | examples_hash).
    my $ns = sha1_hex(join "\x1f",
        lc($opt{model}), $opt{prompt_hash}, $opt{examples_hash});

    my $self = bless {
        dbh           => $dbh,
        ns            => $ns,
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

sub namespace { $_[0]->{ns} }

sub _ensure_namespace {
    my $self = shift;
    my $sth = $self->{dbh}->prepare("SELECT 1 FROM namespaces WHERE namespace = ?");
    $sth->execute($self->{ns});
    return if $sth->fetchrow_array;

    my $base = $self->_make_label;
    my $ins = $self->{dbh}->prepare(
        "INSERT INTO namespaces
         (namespace, label, model, prompt_path, prompt_hash,
          examples_path, examples_hash, created_at)
         VALUES (?,?,?,?,?,?,?,?)"
    );
    my $now = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime);
    my @row = ($self->{ns}, $base, $self->{model},
               $self->{prompt_path}, $self->{prompt_hash},
               $self->{examples_path}, $self->{examples_hash}, $now);

    eval { $ins->execute(@row); 1 } or do {
        # Label collision (e.g. same model/files/minute, different content):
        # append 6-char hash prefix to guarantee uniqueness.
        $row[1] = $base . '-' . substr($self->{ns}, 0, 6);
        $ins->execute(@row);
    };
}

sub _make_label {
    my $self = shift;
    my $p = basename($self->{prompt_path});   $p =~ s/\.[^.]+$//;
    my $e = basename($self->{examples_path}); $e =~ s/\.[^.]+$//;
    my $ts = strftime('%y/%m/%d-%H:%M', localtime);
    return "$self->{model}-$p-$e-$ts";
}

sub _load {
    my $self = shift;
    my $sth = $self->{dbh}->prepare(
        "SELECT hash, grp, reason FROM cache WHERE namespace = ?");
    $sth->execute($self->{ns});
    while (my $r = $sth->fetchrow_arrayref) {
        $self->{cache}{ $r->[0] } = [ $r->[1], $r->[2] ];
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

sub _row_hash {
    shift;   # ignore $self
    my ($t, $d, $r) = @_;
    return sha1_hex(join "\x1f", map { encode_utf8(_norm($_)) } $t, $d, $r);
}

sub get {
    my ($self, $t, $d, $r) = @_;
    return undef if $self->{disabled};
    return $self->{cache}{ $self->_row_hash($t, $d, $r) };
}

sub set {
    my ($self, $t, $d, $r, $grp, $reason) = @_;
    return if $self->{disabled};
    my $h = $self->_row_hash($t, $d, $r);
    $self->{dbh}->prepare(
        "INSERT OR REPLACE INTO cache
         (namespace, hash, title, dept, team, grp, reason)
         VALUES (?,?,?,?,?,?,?)"
    )->execute($self->{ns}, $h, $t, $d, $r, $grp, $reason);
    $self->{cache}{$h} = [ $grp, $reason ];
}

sub DESTROY {
    my $self = shift;
    return if $self->{disabled};
    $self->{dbh}->disconnect if $self->{dbh};
}

1;
