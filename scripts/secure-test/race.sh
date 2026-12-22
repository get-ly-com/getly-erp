#!/bin/sh
# 20 browsers open one read-once link at the same moment: exactly one may get the text. Run by run.sh.
set -e
R="${PSQL:?set PSQL} -q -At -v ON_ERROR_STOP=1 -d secure_test"
OUT=$(mktemp -d)
$R -c "insert into chat.secure_messages (tenant_id, token_hash, origin, sender_name, ciphertext, iv, salt, proof_hash, burn)
  select tenant_id, marketing.sha(repeat('e',32)), 'staff', 'Race', repeat('c',400), repeat('i',16), repeat('s',22), marketing.sha(repeat('p',43)), true from chat.secure_messages limit 1"
# Hold the row so every reader is waiting on it before any of them can go
$R -c "begin; select 1 from chat.secure_messages where sender_name = 'Race' for update; select pg_sleep(4); commit" >/dev/null &
sleep 1
for n in $(seq 10 29); do
  $R -c "select marketing.secure_message_take(repeat('e',32), repeat('p',43), null, repeat('r',20) || '$n')->>'ok'" > "$OUT/$n" &
done
wait
echo "race: $(cat "$OUT"/* | grep -c true) of $(cat "$OUT"/* | grep -c .) readers got the text (must be 1 of 20)"
rm -r "$OUT"
