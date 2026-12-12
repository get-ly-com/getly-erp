#!/bin/bash
# runs flowtest.trade_flow for every trade, 6 at a time; one JSON line per trade
cd "$(dirname "$0")"
run(){ r=$(echo "begin; select flowtest.trade_flow('$1'); rollback;" | docker exec -i supabase_db_getly-flowtest psql -U postgres -q -tA 2>&1 | tr -d '\n'); echo "{\"trade\":\"$1\",\"r\":$( [[ $r == \[* ]] && echo "$r" || printf '%s' "$r" | python -c 'import json,sys;print(json.dumps(sys.stdin.read()))')}"; }
export -f run
xargs -P 6 -I{} bash -c 'run {}' < results/trades/codes.txt > results/trades/out.jsonl
echo done
