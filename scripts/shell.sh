#!/usr/bin/env bash
# Opens a bash shell with the experiment settings loaded: $A and $B (kubectl for each site),
# A_HOST, B_HOST, PG_A_HOST and the helpers (fill, apply_a, setenv ...). Type "exit" to leave.
#   scripts/shell.sh                 local settings
#   SITE_ENV=cloud scripts/shell.sh  cloud settings
cd "$(dirname "$0")/.." || exit 1
export SITE_ENV=${SITE_ENV:-local}
RC=$(mktemp)
cat > "$RC" <<RC
[ -f ~/.bashrc ] && source ~/.bashrc
source scripts/lib.sh
PS1='[chaos:\$SITE_ENV] \W \\$ '
echo "Settings loaded from env/\$SITE_ENV.env. Try: \\\$A get pods   (type exit to leave)"
RC
bash --rcfile "$RC" -i
rm -f "$RC"
