use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../src/perl/lib";
use LocationSlugParser;

my $data = {
    germany => {
        berlin => { slugs => [qw(berlin)] },
        hesse => { slugs => ['frankfurt-am-main'] },
        hamburg => { slugs => [qw(hamburg)] },
        'north-rhine-westphalia' => { slugs => [qw(koln cologne)] },
        bavaria => { slugs => [qw(munchen munich)] },
        'baden-wurttemberg' => { slugs => [qw(stuttgart)] },
        slugs => [qw(germany deutschland)],
    },
    spain => {
        catalonia => { slugs => [qw(barcelona)] },
        slugs => [qw(spain espana)],
    },
    vietnam => {
        hanoi => { slugs => [qw(hanoi hanoi-vietnam hanoi-or-ho-chi-minh-city)] },
        'ho-chi-minh-city' => { slugs => [qw(ho-chi-minh-city ho-chi-minh ho-chi-minh-vietnam hanoi-or-ho-chi-minh-city)] },
        slugs => [qw(vietnam vietnam-remote)],
    },
    'united-states' => {
        'north-carolina' => { slugs => [qw(charlotte)] },
        colorado => { slugs => [qw(denver broomfield colorado-springs fort-collins)] },
        'new-york' => { slugs => [qw(new-york new-york-city ny)] },
        georgia => { slugs => [qw(atlanta)] },
        california => { slugs => [qw(san-francisco long-beach torrance costa-mesa irvine ca)] },
        washington => { slugs => [qw(bellevue seattle)] },
        maryland => { slugs => [qw(bethesda)] },
        massachusetts => { slugs => [qw(boston waltham)] },
        nevada => { slugs => [qw(las-vegas)] },
        pennsylvania => { slugs => [qw(pittsburgh)] },
        virginia => { slugs => [qw(reston)] },
        oregon => { slugs => [qw(portland or)] },
        slugs => [qw(united-states usa us u-s)],
    },
    netherlands => {
        'north-holland' => { slugs => [qw(amsterdam)] },
        'south-holland' => { slugs => [qw(rotterdam)] },
        slugs => [qw(netherlands)],
    },
    romania => { bucharest => { slugs => [qw(bucuresti bucharest)] }, slugs => [qw(romania)] },
    austria => { vienna => { slugs => [qw(vienna)] }, slugs => [qw(austria)] },
    bulgaria => { slugs => [qw(bulgaria)] },
    croatia => { slugs => [qw(croatia)] },
    cyprus => { slugs => [qw(cyprus)] },
    argentina => { slugs => [qw(argentina)] },
    brazil => { slugs => [qw(brazil)] },
    chile => { slugs => [qw(chile)] },
    canada => { slugs => [qw(canada)] },
    georgia => { slugs => [qw(georgia)] },
};

my $parser = LocationSlugParser->new(data => $data);

sub pairs {
    my ($result) = @_;
    return [ sort map {
        $_->{country} . (defined $_->{state} ? ':' . $_->{state} : '')
    } @{ $result->{locations} } ];
}

is_deeply(pairs($parser->parse('barcelona-spain-berlin-berlin-germany')),
    [qw(germany:berlin spain:catalonia)], 'multiple countries with cities');

is_deeply(pairs($parser->parse('barcelona-spain-berlin-berlin-germany-bucuresti-bucharest-romania-vienna-vienna-austria')),
    [qw(austria:vienna germany:berlin romania:bucharest spain:catalonia)],
    'multiple city-country groups in one slug');

is_deeply(pairs($parser->parse('berlin-frankfurt-am-main-hamburg-koln-munchen-stuttgart')),
    [qw(germany:baden-wurttemberg germany:bavaria germany:berlin germany:hamburg germany:hesse germany:north-rhine-westphalia)],
    'multiple cities without country anchors');

is_deeply(pairs($parser->parse('amsterdam-north-holland-netherlands')),
    [qw(netherlands:north-holland)], 'single multi-part location');

is_deeply(pairs($parser->parse('bellevue-washington-united-states')),
    [qw(united-states:washington)], 'city and state with country anchor');

is_deeply(pairs($parser->parse('charlotte-north-carolina-united-states-denver-colorado-united-states-new-york-new-york-united-states')),
    [qw(united-states:colorado united-states:new-york united-states:north-carolina)],
    'multiple US locations');

is_deeply(pairs($parser->parse('bulgaria-croatia-cyprus')),
    [qw(bulgaria croatia cyprus)], 'consecutive country list');

is_deeply(pairs($parser->parse('remote-argentina-remote-brazil')),
    [qw(argentina brazil)], 'remote country list');

is_deeply(pairs($parser->parse('hanoi-or-ho-chi-minh-city')),
    [qw(vietnam:hanoi vietnam:ho-chi-minh-city)], 'ambiguous same-country alias preserves both options');

is_deeply(pairs($parser->parse('atlanta-georgia-united-states')),
    [qw(united-states:georgia)], 'Georgia state is not mistaken for Georgia country');

is_deeply(pairs($parser->parse('georgia-united-states')),
    [qw(georgia united-states)], 'ambiguous Georgia remains two explicit country candidates without city context');

is_deeply(pairs($parser->parse('san-francisco-ca-new-york-ny-portland-or-or-remote-within-canada-or-united-states')),
    [qw(canada united-states united-states:california united-states:new-york united-states:oregon)],
    'two-letter state abbreviations are contextual and remote country alternatives are retained');

my $partial = $parser->parse('knownville-germany');
is($partial->{status}, 'partial', 'unknown city retains known country and reports unresolved text');
is_deeply(pairs($partial), [qw(germany)], 'unknown city still retains explicit country');

is($parser->parse('remote')->{status}, 'empty', 'remote-only string has no geographic scope');

my $exact = $parser->parse('hanoi-vietnam');
is_deeply(pairs($exact), [qw(vietnam:hanoi)], 'exact full slug fast path');

is_deeply(pairs($parser->parse('ho-chi-minh-city-ho-chi-minh-city-vietnam')),
    [qw(vietnam:ho-chi-minh-city)], 'long exact child slug fast path');

done_testing;
