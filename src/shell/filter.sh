perl filter-time.pl -c 10 -d 90 < ../working/all-platforms.csv > ../working/days90.csv

# This matches locations containing “Germany” or “Remote”, case-insensitively, plus empty locations.
csvgrep -c 8 -r '(?i)(Germany|Remote)|^$' ../working/days90.csv > ../working/location.csv

perl filterdep.pl -dep departments.json -g "Engineering & Technology" -c 5 < ../working/location.csv  > ../working/eng.csv

perl filterdep.pl -dep departments.json -g "" -c 5 < ../working/location.csv  > ../working/no-dep.csv

# perl guess-dep.pl -url 'http://localhost:11434/api/chat' -m "qwen3.5:0.8b" -e department-examples.json -d dep-defenition.json -p department-v2.md < ../working/no-dep.csv > ../working/guessed-dep.csv

cat ../working/no-dep.csv | split -l 500 -d -a 3 --additional-suffix=.csv - ../working/no-dep-part-

for file in ../working/no-dep-part-*.csv; do
  suffix=${file##*-}
  suffix=${suffix%.csv}

  perl guess-dep.pl \
    -url 'http://localhost:11434/api/chat' \
    -m 'qwen3.5:0.8b' \
    -e department-examples.json \
    -d dep-defenition.json \
    -p department-v2.md \
    < "$file" \
    > "../working/guessed-dep-${suffix}.csv"

  sleep 60
  exit 0
done


