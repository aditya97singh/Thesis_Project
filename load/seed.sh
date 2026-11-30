#!/usr/bin/env bash
# Creates 50 accounts through the router and saves their ids for the load script.
# Run once per environment, after scripts/50-router.sh.
source "$(dirname "$0")/../scripts/lib.sh"
set -e
curl -sf -X POST "$ROUTER_URL/accounts/seed?n=50" | jq '.account_ids' > load/accounts.json
echo "Saved $(jq length load/accounts.json) account ids to load/accounts.json"
