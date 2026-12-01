#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);

my $dir = tempdir(CLEANUP => 1);
my $infile  = "$dir/in.csv";
my $errfile = "$dir/err.txt";

sub _write {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print $fh $content; close $fh;
}

# Run one script, return (rc, stdout, stderr) — no shell quoting games.
sub run_script {
    my ($script, $args, $input) = @_;
    _write($infile, $input);
    unlink $errfile;
    my $out = qx{perl $script $args < $infile 2>$errfile};
    my $rc = $? >> 8;
    my $err = '';
    if (-f $errfile) {
        open my $ef, '<', $errfile or die;
        local $/; $err = <$ef>; close $ef;
    }
    return ($rc, $out, $err);
}

# -------------------------------------------------------------------------
# filter-time.pl: unparseable date -> eval catches -> row passes through.
# -------------------------------------------------------------------------
{
    my $line = "a,b,c,d,e,f,g,h,i,j,not-a-date,l,m\n";
    my ($rc, $out, $err) = run_script('src/perl/filter-time.pl', '-c 11 -d 180', $line);
    is($rc, 0, 'filter-time: exit 0 on invalid date');
    is($out, $line, 'filter-time: row passes through unchanged');
    like($err, qr/Error processing line/, 'filter-time: logs the parse error');
}

# -------------------------------------------------------------------------
# filter-loc.pl: unbalanced CSV quote -> eval catches -> row passes through.
# -------------------------------------------------------------------------
{
    my $line = "a,b,c,d,e,f,g,\"unclosed,false,onsite,x,y,z\n";
    my ($rc, $out, $err) = run_script('src/perl/filter-loc.pl', "-c 8 -m 'germany'", $line);
    is($rc, 0, 'filter-loc: exit 0 on invalid CSV');
    is($out, $line, 'filter-loc: row passes through unchanged');
    like($err, qr/Error processing line/, 'filter-loc: logs the parse error');
}

# -------------------------------------------------------------------------
# filter-dep.pl: unbalanced CSV quote -> eval catches -> row passes through.
# -------------------------------------------------------------------------
{
    my $mapfile = "$dir/dep.json";
    _write($mapfile, '{"Engineering & Technology":["Engineering"]}');
    my $line = "a,b,c,d,\"unclosed,e,f,g\n";
    my ($rc, $out, $err) = run_script(
        'src/perl/filter-dep.pl',
        "-dep $mapfile -g 'Engineering & Technology' -c 5",
        $line,
    );
    is($rc, 0, 'filter-dep: exit 0 on invalid CSV');
    is($out, $line, 'filter-dep: row passes through unchanged');
    like($err, qr/Error processing line/, 'filter-dep: logs the parse error');
}

done_testing;
