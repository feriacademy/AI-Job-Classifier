#!/bin/perl -w

use strict;
use warnings;
use utf8;

use JSON::PP qw(decode_json encode_json);
use Text::CSV_XS;
use LWP::UserAgent;
use Data::Dumper;

my ($model, $ollamaURL, $examplesPath, $departmentPath, $promptPath);

while (@ARGV) {
    my $arg = shift;
    $model   = shift if $arg =~ /^-m$/;
	$ollamaURL    = shift if $arg =~ /^-url$/;
    $examplesPath   = shift if $arg =~ /^-e$/;
	$departmentPath	=  shift if $arg =~ /^-d$/;
	$promptPath	=  shift if $arg =~ /^-p$/;
}

die "Usage: guess-dep.pl -url 'http://localhost:11434/api/chat' -m model -e examples.json -d departments.json -p prompt.md < jobs.csv\n"
    unless defined $model && defined $ollamaURL && defined $examplesPath && defined $departmentPath && defined $promptPath;

# my $model = $ENV{OLLAMA_MODEL} // 'qwen3.5:0.8b';
# my $ollamaURL = "http://localhost:11434/api/chat";

my $examples   = read_json($examplesPath);
my $departments = read_json($departmentPath);
my $prompt     = read_text($promptPath);

die "$examplesPath must contain a JSON array\n" unless ref($examples) eq 'ARRAY';
die "$departmentPath must contain a JSON object\n" unless ref($departments) eq 'HASH';

$$departments{'unclassified'} = [];

my $depSlugs = create_slug($departments);
my $schema = create_schema($departments);
my $messages = system_prompt($prompt, $departments);
my $exmeg = create_examples($examples);
push @$messages, @$exmeg;

my $csv = Text::CSV_XS->new({binary    => 1, auto_diag => 1,});
my $outCsv = Text::CSV_XS->new({binary    => 1, auto_diag => 1,});

#print Dumper $messages;

while (my $line = <STDIN>) {
    chomp $line;
    next if $line eq '';

    if(! $csv->parse($line)){
		print STDERR "Invalid CSV: $line\n";
		next;
	}

    my @list = $csv->fields;

    # These are zero-based column indexes, as in your example.
    my ($group, $reason) = ai_classify($list[3] // '',$list[4] // '', $list[5] // '',);

	if(! exists $$depSlugs{$group} || $reason eq '') {
	    print STDERR "Model returned an unknown group: $group or empty reason: $reason\n"
	}

    my @output = (@list, $group, $reason);
    $outCsv->print(*STDOUT, \@output);
    print "\n";
}

sub ai_classify {
    my ($title, $department, $team) = @_;


	my $finalMsg = {
            role    => 'user',
            content => job_text($title, $department, $team),
        };

	#print Dumper $finalMsg;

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
    	print STDERR "Ollama request failed: " . $response->status_line . "\n";
		print STDERR Dumper $response;
	    return ("", "");
	}

    my $ollamaResult = decode_json($response->decoded_content);

	if (! exists $ollamaResult->{message}{content}) {
    	print STDERR "Ollama returned no message content: " . $response->status_line . "\n";
		print STDERR Dumper $response;
	    return ("", "");
	}

    my $result = decode_json($ollamaResult->{message}{content});
	#print Dumper $result;

    return ($result->{group} // '', $result->{reason} // '');
}

sub system_prompt {
	my ($prompt, $departments) = @_;

	my @groups = keys %$departments;

	#my $groupsStr = join("\n", map { "- " . norm($_).": \"$_, ".substr(join(", ",@{$departments->{$_}}),0,150)." ...\"" } @groups);
	my $groupsStr = join("\n", map { "- " . norm($_).": \"$_; ".$departments->{$_}."\"" } @groups);
	#my $groupsStr = join("\n", map { "- " . norm($_) } @groups);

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

sub norm {
	my ($str) = @_;
    $str = lc $str;                       # normalize FIRST
    $str =~ s/[^a-z\s]/ /g;
    $str =~ s/\s+/ /g;
    $str =~ s/^\s+|\s+$//g;
    $str =~ s/\s/-/g;
	return $str;
}

