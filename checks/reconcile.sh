#!/usr/bin/env bash
# Usage: checks/reconcile.sh RUN_ID CONTEXT POD
#   CONTEXT/POD: the database that ends up serving (Site B after a failover, else Site A)
# Optional: OTHER_CONTEXT and OTHER_POD for the other site, to count split-brain payments.
# Writes results/RUN_ID/reconcile.json with:
#   lost                  acknowledged payments missing from the serving database
#   duplicates            receipts stored more than once
#   unbalanced_accounts   balances that differ from the sum of their payments
#   stored_not_acked      payments stored although the client never got a success reply
#                         (the client gave up or retried: ambiguous outcomes, not loss)
#   only_on_other_site    payments only the other site has (null if it couldn't be read)
#   in_doubt_on_other_site  sessions on the other site still waiting for synchronous replication:
#                         their commits are on its disk but not yet visible to other sessions,
#                         so only_on_other_site can't count them (null if it couldn't be read)
set -u
cd "$(dirname "$0")/.."
RUN=$1; CTX=$2; POD=$3; OUT=results/$RUN
num() { case "$1" in ''|*[!0-9]*) echo null ;; *) echo "$1" ;; esac; }   # null if a query failed
q() { kubectl --context "$1" -n bank exec "$2" -c postgres -- psql -d payments -At -c "$3"; }

grep -oE 'ACK [^ ]+' "$OUT/console.log" | awk '{print $2}' | sort -u > "$OUT/acked.txt"
LOST=""; UNACKED=""
if q "$CTX" "$POD" "SELECT receipt FROM payments WHERE receipt LIKE '$RUN-%'" > "$OUT/in_db.raw"; then
  sort -u "$OUT/in_db.raw" > "$OUT/in_db.txt"
  LOST=$(comm -23 "$OUT/acked.txt" "$OUT/in_db.txt" | wc -l | tr -d ' ')
  UNACKED=$(comm -13 "$OUT/acked.txt" "$OUT/in_db.txt" | wc -l | tr -d ' ')
else
  echo "Could not read payments from $POD ($CTX): lost and stored_not_acked are null" >&2
  : > "$OUT/in_db.txt"
fi
rm -f "$OUT/in_db.raw"
DUPES=$(q "$CTX" "$POD" "SELECT count(*) FROM (SELECT receipt FROM payments
  WHERE receipt LIKE '$RUN-%' GROUP BY receipt HAVING count(*) > 1) d")
BAD=$(q "$CTX" "$POD" "SELECT count(*) FROM accounts a LEFT JOIN
  (SELECT account_id, SUM(amount) AS s FROM payments GROUP BY account_id) p
  ON p.account_id = a.id WHERE a.balance <> COALESCE(p.s, 0)")

SPLIT=null; INDOUBT=null
if [ -n "${OTHER_CONTEXT:-}" ] && [ -n "${OTHER_POD:-}" ]; then
  # The read must succeed on its own: a fenced or unreachable database gives null, not 0
  if q "$OTHER_CONTEXT" "$OTHER_POD" "SELECT receipt FROM payments WHERE receipt LIKE '$RUN-%'" \
       > "$OUT/in_other_db.raw" 2>/dev/null; then
    sort -u "$OUT/in_other_db.raw" > "$OUT/in_other_db.txt"
    SPLIT=$(comm -23 "$OUT/in_other_db.txt" "$OUT/in_db.txt" | wc -l | tr -d ' ')
  fi
  rm -f "$OUT/in_other_db.raw"
  W=$(q "$OTHER_CONTEXT" "$OTHER_POD" "SELECT count(*) FROM pg_stat_activity WHERE wait_event = 'SyncRep'" 2>/dev/null) && INDOUBT=$W
fi

jq -n --arg run "$RUN" --argjson acked "$(wc -l < "$OUT/acked.txt" | tr -d ' ')" \
  --argjson lost "$(num "$LOST")" --argjson dupes "$(num "$DUPES")" --argjson bad "$(num "$BAD")" \
  --argjson unacked "$(num "$UNACKED")" --argjson split "$(num "$SPLIT")" \
  --argjson indoubt "$(num "$INDOUBT")" \
  '{run:$run, acked:$acked, lost:$lost, duplicates:$dupes, unbalanced_accounts:$bad,
    stored_not_acked:$unacked, only_on_other_site:$split, in_doubt_on_other_site:$indoubt}' \
  | tee "$OUT/reconcile.json"
