## build the base
spike/perl/build-base-wp.pl data/workplace.json data/admin1CodesASCII.txt > working/wp/base-wp.json

## find missing slugs
spike/perl/missing-locations.pl -c 8 -f working/wp/base-wp.json < working/all-platforms.csv > working/missing.txt

## categorize missing slugs 
use prompt.md + working/missing.txt => llm => working/wp/wp53.json

## prune the json
python3 spike/python/prune5.py data/geo-data.json data/admin1CodesASCII.txt < working/wp/wp53.json  > working/wp/wp53.prune.json 


## merge the jsons
spike/perl/loc-merge.pl working/wp/base-wp.json data/wp-world.json > working/wp/wp-base-world-1-52.json
spike/perl/loc-merge.pl working/wp/working/wp/wp-base-world-1-52.json data/wp53.prune.norm.json > working/wp/wp-base-world-1-53.json

## find missing slugs
spike/perl/missing-locations.pl -c 8 -f working/wp/wp-base-world-1-53.json < working/all-platforms.csv > working/missing.txt
