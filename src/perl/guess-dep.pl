#!/bin/perl -w

use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/lib";

use Time::HiRes qw(sleep);
use JSON::PP qw(decode_json encode_json);
use Text::CSV_XS;
use LWP::UserAgent;
use Data::Dumper;
use Digest::SHA qw(sha1_hex);
use Cwd qw(realpath);

use DepCache;

binmode STDIN,  ':encoding(UTF-8)';
binmode STDOUT, ':encoding(UTF-8)';

my ($model, $ollamaURL, $examplesPath, $departmentPath, $promptPath,$dbPath);
my ($titleCol, $depCol, $teamCol) = (4, 5, 6); # 1-based defaults: title, department, team

while (@ARGV) {
    my $arg = shift;
    $model          = shift if $arg =~ /^-m$/;
    $ollamaURL      = shift if $arg =~ /^-url$/;
    $examplesPath   = shift if $arg =~ /^-e$/;
    $departmentPath = shift if $arg =~ /^-d$/;
    $promptPath     = shift if $arg =~ /^-p$/;
    $titleCol       = shift if $arg =~ /^-tc$/;
    $depCol         = shift if $arg =~ /^-dc$/;
    $teamCol        = shift if $arg =~ /^-rc$/;
	$dbPath			= shift if $arg =~ /^-db$/;
}
# Convert 1-based CLI args to 0-based Perl indexes
$titleCol--; $depCol--; $teamCol--;

die "Usage: guess-dep.pl -url 'http://localhost:11434/api/chat' -m model -e examples.json -d departments.json -p prompt.md [-db CACHE] < jobs.csv\n"
    unless defined $model && defined $ollamaURL && defined $examplesPath && defined $departmentPath && defined $promptPath;

my $examples   = read_json($examplesPath);
my $departments = read_json($departmentPath);
my $prompt     = read_text($promptPath);

die "$examplesPath must contain a JSON array\n" unless ref($examples) eq 'ARRAY';
die "$departmentPath must contain a JSON object\n" unless ref($departments) eq 'HASH';

my $cache = DepCache->new(
    path          => $dbPath // '',
    model         => $model,
    prompt_path   => rel_to_root($promptPath),
    prompt_hash   => sha1_hex(slurp_raw($promptPath)),
    examples_path => rel_to_root($examplesPath),
    examples_hash => sha1_hex(slurp_raw($examplesPath)),
);

$$departments{'unclassified'} = [];

my $depSlugs = create_slug($departments);
my $schema = create_schema($departments);
my $messages = system_prompt($prompt, $departments);
my $exmeg = create_examples($examples);
push @$messages, @$exmeg;

my $csv = Text::CSV_XS->new({binary    => 1, auto_diag => 1,});
my $outCsv = Text::CSV_XS->new({binary    => 1, auto_diag => 1,});

my $count = 1;
while (my $line = <STDIN>) {
    my $ok = eval {
        my $output = process_line($line, $csv, $outCsv, $depSlugs);
	    print $output if defined $output;
        1;
    };
    if (!$ok) {
        print STDERR "Error processing line: $@";
        eval { print $line; 1 } or print STDERR "Failed to pass-through line: $!\n";
        next;
    }

    if ($count % 10 == 0) {
        sleep(60);
    }
}

# Returns output CSV line (with trailing newline) with appended group & reason,
# or empty string if line was empty/invalid (empty string indicates no output).
sub process_line {
    my ($line, $csv, $outCsv, $depSlugs) = @_;
    my $clean = $line;
    chomp $clean;
    return undef if $clean eq '';

    $csv->parse($clean) or die "Invalid CSV: $clean\n";

    my @list = $csv->fields;
    my ($group, $reason) = ai_classify($list[$titleCol] // '', $list[$depCol] // '', $list[$teamCol] // '');

    if(! exists $$depSlugs{$group} || $reason eq '') {
        die "Model returned an unknown group: $group or empty reason: $reason\n";
    }

    my @output = (@list, $group, $reason);
    $outCsv->combine(@output);
    my $out = $outCsv->string() . "\n";
    return $out;
}

sub ai_classify {
    my ($title, $department, $team) = @_;
    if (my $hit = $cache->get($title, $department, $team)) {
        return @$hit;
    }
    my ($group, $reason) = llm_classify($title, $department, $team);
    $cache->set($title, $department, $team, $group, $reason);
    $count++;
    return ($group, $reason);
}

sub llm_classify {
    my ($title, $department, $team) = @_;
	
    my $finalMsg = {
            role    => 'user',
            content => job_text($title, $department, $team),
        };
	#print STDERR Dumper $finalMsg;
    my @requestMessages = (@$messages, $finalMsg);
    my $requestData = {
        model    => $model,
        messages => \@requestMessages,
        format   => $schema,
        stream   => JSON::PP::false,
        think    => JSON::PP::false,
        options  => {
            temperature => 0,
            num_ctx     => 2048,
            num_predict => 150,
        },
    };

    my $ua = LWP::UserAgent->new(timeout => 300);
    my $response = $ua->post(
        $ollamaURL,
        'Content-Type' => 'application/json',
        Content        => encode_json($requestData),
    );

    if (! $response->is_success) {
        die "Ollama request failed: " . $response->status_line . "\n";
    }

    my $ollamaResult = eval { decode_json($response->decoded_content) };
    die "Ollama JSON decode error: $@" if $@;
    die "Ollama result is not a hash" unless ref $ollamaResult eq 'HASH';

    if (! exists $ollamaResult->{message}{content}) {
        die "Ollama returned no message content: " . $response->status_line . "\n";
    }

    my $result = eval { decode_json($ollamaResult->{message}{content}) };
    die "Result JSON decode error: $@" if $@;
    die "Result is not a hash" unless ref $result eq 'HASH';
	#print STDERR Dumper $result;
    return ($result->{group} // '', $result->{reason} // '');
}

sub system_prompt {
    my ($prompt, $departments) = @_;
    my @groups = keys %$departments;
    my $groupsStr = join("\n", map { "- " . norm($_).": \"$_; ".$departments->{$_}."\"" } @groups);
    my $systemPrompt = $prompt . "\n\nGroups:\n" . $groupsStr; 
    my $messages = [{
        role    => 'system',
        content => $systemPrompt,
    }];
    return $messages;
}

sub create_examples {
    my ($examples) = @_;
    my $messages = [];

    for my $example (@$examples) {
        next unless ref($example) eq 'HASH';
        push @$messages,
            {
                role => 'user',
                content => job_text(
                    $example->{title} // '',
                    $example->{department} // '',
                    $example->{team} // '',
                ),
            },
            {
                role => 'assistant',
                content => encode_json({
                    reason => $example->{reason} // '',
                    group  => $example->{group} // 'unclassified',
                }),
            };
    }
    return $messages;
}

sub create_schema {
    my ($departments) = @_;
    my @groups = map {norm($_)} keys %$departments;
    my $schema = {
        type       => 'object',
        properties => {
            reason => { type => 'string' },
            group  => { type => 'string', enum => \@groups },
        },
        required => [qw(reason group)],
    };
    return $schema;
}

sub create_slug {
    my ($hash) = @_;
    my $slugs = {};
    for my $key (keys %$hash) {
        $$slugs{norm($key)} = 1;
    }
    return $slugs;
}

sub job_text {
    my ($title, $department, $team) = @_;
    return "Title: $title\nDepartment: $department\nTeam: $team";
}

sub read_text {
    my ($path) = @_;
    open my $fh, '<:encoding(UTF-8)', $path
        or die "Cannot open $path: $!\n";
    local $/;
    my $text = <$fh>;
    close $fh;
    return $text;
}

sub read_json {
    my ($path) = @_;
    return decode_json(read_text($path));
}

sub slurp_raw {
    my ($p) = @_;
    open my $fh, '<:raw', $p or die "Cannot open $p: $!";
    local $/; my $b = <$fh>; close $fh;
    return $b;
}

sub norm {
	my ($str) = @_;
    $str = lc $str;
    $str =~ s/[^a-z\s]/ /g;
    $str =~ s/^\s+|\s+$//g;
    $str =~ s/\s+/-/g;
	return $str;
}

sub rel_to_root {
    my ($p) = @_;
    my $root = realpath("$FindBin::Bin/../..") or die "cannot resolve repo root: $!";
    my $abs  = realpath($p)                    or die "cannot resolve $p: $!";
    my $rel  = $abs;
    $rel =~ s{^\Q$root\E/+}{};                 # strip "<root>/"
    return $rel;
}
