#!/bin/perl -w
use strict;
use warnings;
use utf8;

use Time::HiRes qw(sleep);
use IO::Handle;
use JSON::PP;
use Text::CSV_XS;
use LWP::UserAgent;
use Digest::SHA qw(sha1_hex);
use Cwd qw(realpath);

use FindBin;
use lib "$FindBin::Bin/lib";
use TextNormalizer qw(slugify stripSlugify normalize);
use Cache;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

# Inputs (1-based CLI): title, location, isRemote, workplaceType
# Outputs (cols 14..18): arrangement, scope, countries, regions, reason
# Classification only. Filtering happens in the shell via filter-loc.pl.

my ($model, $ollamaURL, $examplesPath, $workplacePath, $promptPath, $dbPath);
my ($titleCol, $locCol, $isRemCol, $wpTypeCol) = (4, 8, 9, 10);

while (@ARGV) {
    my $arg = shift;
    $model         = shift if $arg =~ /^-m$/;
    $ollamaURL     = shift if $arg =~ /^-url$/;
    $examplesPath  = shift if $arg =~ /^-e$/;
    $workplacePath = shift if $arg =~ /^-w$/;
    $promptPath    = shift if $arg =~ /^-p$/;
    $dbPath        = shift if $arg =~ /^-db$/;
    $titleCol      = shift if $arg =~ /^-tc$/;
    $locCol        = shift if $arg =~ /^-lc$/;
    $isRemCol      = shift if $arg =~ /^-rc$/;
    $wpTypeCol     = shift if $arg =~ /^-wc$/;
}
$titleCol--; $locCol--; $isRemCol--; $wpTypeCol--;

die "Usage: guess-wp.pl -url URL -m MODEL -e EXAMPLES -w WORKPLACE -p PROMPT [-db CACHE] < jobs.csv\n"
    unless defined $model && defined $ollamaURL && defined $examplesPath
        && defined $workplacePath && defined $promptPath;

my $csv    = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $outCsv = Text::CSV_XS->new({ binary => 1, auto_diag => 1 });
my $json = JSON::PP->new->utf8;

my $examples  = read_json($examplesPath);
my $workplace = read_json($workplacePath);
my $prompt    = read_text($promptPath);

die "$examplesPath must contain a JSON array\n"   unless ref($examples)  eq 'ARRAY';
die "$workplacePath must contain a JSON object\n" unless ref($workplace) eq 'HASH';

my $cache = Cache->new(
    kind          => 'loc',
    nkeys         => 4,
    nvals         => 5,
    path          => $dbPath // '',
    model         => $model,
    prompt_path   => rel_to_root($promptPath),
    prompt_hash   => sha1_hex(slurp_raw($promptPath)),
    examples_path => rel_to_root($examplesPath),
    examples_hash => sha1_hex(slurp_raw($examplesPath)),
);

my $schema   = create_schema($workplace);
my $messages = system_prompt($prompt, $workplace);
push @$messages, @{ create_examples($examples) };

my $misses = 0;
while (my $line = <STDIN>) {
    my $missed = 0;
    my $ok = eval {
		my $output;
        ($output, $missed) = process_line($line, $csv, $outCsv);
        if (defined $output) {
            print $output;
            STDOUT->flush;
        }
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        eval { print $line; 1 } or print STDERR "Failed to pass-through line: $!\n";
        next;
    }
    if ($missed) {
        $misses++;
        sleep(60) if $misses % 10 == 0;
    }
}

sub process_line {
    my ($line, $csv, $outCsv) = @_;
    my $clean = $line;
    chomp $clean;

    return (undef, 0) if $clean eq '';

    $csv->parse($clean) or die "Invalid CSV: $clean\n";
    my @list = $csv->fields;

    my ($arr, $scope, $countries, $regions, $reason, $missed) = ai_classify(
        $list[$titleCol]  // '',
        $list[$locCol]    // '',
        $list[$isRemCol]  // '',
        $list[$wpTypeCol] // '',
    );

    my @output = (@list, $arr, $scope,
                  join(',', @$countries), join(',', @$regions), $reason);
    $outCsv->combine(@output);
    return ($outCsv->string() . "\n", $missed);
}

sub ai_classify {
    my ($title, $location, $isRemote, $wpType) = @_;

    if (my $hit = $cache->get($title, $location, $isRemote, $wpType)) {
        my @countries = length $hit->[2] ? split /,/, $hit->[2] : ();
        my @regions   = length $hit->[3] ? split /,/, $hit->[3] : ();
        return ($hit->[0], $hit->[1], \@countries, \@regions, $hit->[4], 0);
    }

    my ($arr, $scope, $countries, $regions, $reason)
        = llm_classify($title, $location, $isRemote, $wpType);

    # Drop anything the model invented that isn't in workplace.json.
    $countries = [ grep { $workplace->{countries}{$_} } @$countries ];
    $regions   = [ grep { $workplace->{regions}{$_}   } @$regions   ];

    $cache->set($title, $location, $isRemote, $wpType,
        $arr, $scope,
        join(',', @$countries), join(',', @$regions), $reason);

    return ($arr, $scope, $countries, $regions, $reason, 1);
}

sub llm_classify {
    my ($title, $location, $isRemote, $wpType) = @_;

    my $requestData = {
        model    => $model,
        messages => [ @$messages,
                      { role => 'user',
                        content => loc_text($title, $location, $isRemote, $wpType) } ],
        format   => $schema,
        stream   => JSON::PP::false,
        think    => JSON::PP::false,
        options  => { temperature => 0, num_ctx => 4096, num_predict => 300 },
    };

    my $ua = LWP::UserAgent->new(timeout => 300);
    my $response = $ua->post(
        $ollamaURL,
        'Content-Type' => 'application/json',
        Content        => $json->encode($requestData),
    );
    die "Ollama request failed: " . $response->status_line . "\n"
        unless $response->is_success;

    my $ollamaResult = eval { json_decode($response->decoded_content) };
    die "Ollama JSON decode error: $@" if $@;
    die "Ollama result is not a hash" unless ref $ollamaResult eq 'HASH';
    die "Ollama returned no message content\n" unless exists $ollamaResult->{message}{content};

    my $result = eval { json_decode($ollamaResult->{message}{content}) };
    die "Result JSON decode error: $@" if $@;
    die "Result is not a hash" unless ref $result eq 'HASH';

    return (
        $result->{arrangement} // "unknown",
        $result->{scope}       // "unknown",
        $result->{countries} // [],
        $result->{regions}   // [],
        normalize($result->{reason} // ""),
    );
}

sub system_prompt {
    my ($prompt, $workplace) = @_;
    my $arr_list = join ', ', @{ $workplace->{arrangements} };
    my $scopes   = join "\n",
        map { "  - $_: $workplace->{scopes}{$_}{description}" }
        sort keys %{ $workplace->{scopes} };
    my $regions  = join ', ', sort keys %{ $workplace->{regions} };
    my $extra = join "\n",
        "Allowed arrangements: $arr_list",
        "Allowed scopes:",
        $scopes,
        "Allowed region names: $regions",
        "For countries, use ISO 3166-1 alpha-2 codes (US, DE, IN, ...).";
    return [{ role => 'system', content => $prompt . "\n\n" . $extra }];
}

sub create_examples {
    my ($examples) = @_;
    my @m;
    for my $ex (@$examples) {
        next unless ref($ex) eq 'HASH';
        push @m,
            { role => 'user', content => loc_text(
                $ex->{title} // '', $ex->{location} // '',
                $ex->{isRemote} // '', $ex->{workplaceType} // '',
            ) },
            { role => 'assistant', content => $json->encode({
                reason      => $ex->{reason}      // '',
                arrangement => $ex->{arrangement} // 'unknown',
                scope       => $ex->{scope}       // 'unknown',
                countries   => $ex->{countries}   // [],
                regions     => $ex->{regions}     // [],
            }) };
    }
    return \@m;
}

sub create_schema {
    my ($workplace) = @_;
    return {
        type       => 'object',
        properties => {
            reason      => { type => 'string' },
            arrangement => { type => 'string', enum => $workplace->{arrangements} },
            scope       => { type => 'string',
                             enum => [ sort keys %{ $workplace->{scopes} } ] },
            countries   => { type => 'array', items => { type => 'string' } },
            regions     => { type => 'array',
                             items => { type => 'string',
                                        enum => [ sort keys %{ $workplace->{regions} } ] } },
        },
        required => [qw(reason arrangement scope countries regions)],
    };
}

sub loc_text {
    my ($title, $location, $isRemote, $wpType) = @_;
    return "Title: $title\nLocation: $location\nisRemote: $isRemote\nworkplaceType: $wpType";
}

sub read_text {
    my ($p) = @_;
    open my $fh, '<:encoding(UTF-8)', $p or die "Cannot open $p: $!\n";
    local $/; my $t = <$fh>; close $fh;
    return $t;
}

sub read_json {
    my ($p) = @_;
    my $content = read_text($p);
    return json_decode($content);
}

sub slurp_raw {
    my ($p) = @_;
    open my $fh, '<:raw', $p or die "Cannot open $p: $!";
    local $/; my $b = <$fh>; close $fh;
    return $b;
}

sub rel_to_root {
    my ($p) = @_;
    my $root = realpath("$FindBin::Bin/../..") or return $p;
    my $abs  = realpath($p)                    or return $p;
    return $abs unless index($abs, "$root/") == 0;
    return substr($abs, length($root) + 1);
}

# JSON::PP->utf8 wants UTF-8 *bytes*. HTTP responses and :encoding(UTF-8)
# filehandles may hand us decoded character strings instead, so re-encode
# those first; feeding wide chars straight to the decoder throws
# "Wide character in subroutine entry".
sub json_decode {
    my ($text) = @_;
    return undef unless defined $text;
    utf8::encode($text) if utf8::is_utf8($text);
    return $json->decode($text);
}
