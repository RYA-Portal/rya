#!/usr/bin/env bash
# Runs the pgTAP files in supabase/tests/database against the local stack, side by side.
# Each file is one transaction that is rolled back, so they do not affect each other.
set -uo pipefail
cd "$(dirname "$0")/.."
db="supabase_db_$(sed -n 's/.*"project_id": "\(.*\)".*/\1/p' supabase/config.jsonc | head -1)"
out=$(mktemp -d); fail=0
for f in ${@:-supabase/tests/database/*.test.sql}; do
  docker exec -i "$db" psql -U postgres -XqAt -v ON_ERROR_STOP=1 -v VERBOSITY=terse < "$f" > "$out/$(basename "$f")" 2>&1 &
done
wait
for r in "$out"/*; do
  ok=$(grep -c '^ok ' "$r"); bad=$(grep -c '^not ok ' "$r")
  if [ "$bad" -gt 0 ] || grep -q '^ERROR\|^psql:.*ERROR' "$r" || ! grep -q '^1\.\.' "$r"; then
    fail=1; echo "FAIL $(basename "$r"): $ok passed, $bad failed"; grep -A6 '^not ok\|ERROR' "$r" | cut -c1-300
  else echo "ok   $(basename "$r"): $ok passed"; fi
done
rm -rf "$out"; exit $fail
