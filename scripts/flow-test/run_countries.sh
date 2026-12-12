#!/bin/bash
# every trade screen in every country, 6 countries at a time; one JSON line per country (rolled back)
cd "$(dirname "$0")"; mkdir -p results/countries
docker exec supabase_db_getly-flowtest psql -U postgres -tAc "select country from accounting.country_packs order by 1" > results/countries/codes.txt
run(){ r=$(echo "begin; select flowtest.country_screens('$1'); rollback;" | docker exec -i supabase_db_getly-flowtest psql -U postgres -q -tA 2>&1 | tr -d '\n'); [[ $r == \{* ]] && echo "$r" || printf '%s' "$r" | python -c 'import json,sys;print(json.dumps({"country":sys.argv[1],"run_error":sys.stdin.read()}))' "$1"; }
export -f run
xargs -P 6 -I{} bash -c 'run {}' < results/countries/codes.txt > results/countries/out.jsonl
echo done
