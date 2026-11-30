#!/usr/bin/env bash
# Usage: REPS=5 START=1 scripts/batch.sh async|sync
# Interleaves the four faults inside each repetition, so slow drift spreads evenly.
# About 13-15 minutes per run: 20 runs take roughly 5 hours.
source "$(dirname "$0")/lib.sh"
MODE=$1; START=${START:-1}; REPS=${REPS:-5}
for REP in $(seq "$START" $((START + REPS - 1))); do
  for FAULT in outage brownout lossy partition; do
    echo "$(date '+%F %T') $FAULT $MODE $REP"
    scripts/run.sh "$FAULT" "$MODE" "$REP" || echo "FAILED $FAULT $MODE $REP" >> results/failed.txt
  done
done
