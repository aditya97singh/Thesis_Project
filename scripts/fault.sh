#!/usr/bin/env bash
# Usage: scripts/fault.sh apply|delete brownout|lossy|partition|outage
# Applies or removes one fault by hand (for calibration and checks). run.sh does this itself.
source "$(dirname "$0")/lib.sh"
ACTION=$1; F=$2
case $F in
  brownout)  FILE=chaos/brownout.yaml;      NAME=brownout ;;
  lossy)     NAME=lossy-link; FILE=chaos/lossy-link.yaml; [ -z "${LOSSY_DELAY:-}" ] && FILE=chaos/lossy-link-loss-only.yaml ;;
  partition) FILE=chaos/partition.yaml;     NAME=partition ;;
  outage)    FILE=chaos/outage-isolate.yaml; NAME=outage ;;   # network part only
  *) echo "unknown fault $F"; exit 1 ;;
esac
if [ "$ACTION" = apply ]; then
  apply_a "$FILE"
  sleep 3
  $A describe networkchaos "$NAME" | sed -n '/Status:/,$p'
else
  $A delete networkchaos "$NAME" --ignore-not-found
fi
