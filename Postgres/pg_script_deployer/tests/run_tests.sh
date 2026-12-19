#!/usr/bin/env bash
# Offline tests with a fake psql. No real server is contacted.
set -u
cd "$(dirname "$0")/.." || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/scripts" "$TMP/work"
pass=0; fail=0
check() { # name, condition-result
  if [ "$2" -eq 0 ]; then echo "PASS: $1"; pass=$((pass+1));
  else echo "FAIL: $1"; fail=$((fail+1)); fi
}

cat > "$TMP/bin/psql" <<'EOF'
#!/usr/bin/env bash
# Fake psql: probe (-c) succeeds unless host is badconn; script (-f)
# fails if the file contains FAILME and host is srv2.
host=""; file=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h) host="$2"; shift 2 ;;
    -f) file="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ -z "$file" ]; then
  [ "$host" = "badconn" ] && { echo "could not connect" >&2; exit 1; }
  echo 1; exit 0
fi
if grep -q FAILME "$file" && [ "$host" = "srv2" ]; then
  echo "psql:$file:1: ERROR: simulated failure" >&2; exit 1
fi
echo "CREATE TABLE"
exit 0
EOF
chmod +x "$TMP/bin/psql"
export PATH="$TMP/bin:$PATH"

printf 'CREATE TABLE a(id int);\n' > "$TMP/scripts/01_a.sql"
printf -- '-- FAILME\nCREATE TABLE b(id int);\n' > "$TMP/scripts/02_b.sql"
printf 'CREATE TABLE c(id int);\n' > "$TMP/scripts/03_c.sql"
printf 'srv1 group=prod\nsrv2 group=prod\nbadconn group=other\n' > "$TMP/servers.txt"

run() { (cd "$TMP/work" && bash "$OLDPWD/pg_script_deployer.sh" --servers "$TMP/servers.txt" --scripts-dir "$TMP/scripts" --log-dir "$TMP/work/logs" --no-email "$@"); }
OLDPWD_SAVE="$PWD"

# 1 syntax + shellcheck (if present)
bash -n pg_script_deployer.sh; check "syntax" $?
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning pg_script_deployer.sh; check "shellcheck" $?
fi

# 2 dry-run shows plan, deploys nothing
out="$(run --dry-run --group prod 2>&1)"; rc=$?
echo "$out" | grep -q "Dry run" && [ "$rc" -eq 0 ]; check "dry-run plan" $?
[ ! -f "$TMP/work/logs/deployment_history.csv" ]; check "dry-run writes no history" $?

# 3 approval decline deploys nothing
out="$(echo n | run --group prod 2>&1)"
echo "$out" | grep -q "Declined"; check "approval gate decline" $?

# 4 deploy: srv1 all applied; srv2 fails 02, 03 NOT_RUN; exit 1
out="$(run --group prod --yes 2>&1)"; rc=$?
[ "$rc" -eq 1 ]; check "exit 1 when a script fails" $?
echo "$out" | grep -q "applied=4 skipped=0 failed=1 not_run=1"; check "summary counts first run" $?
grep -q "srv2,postgres,02_b.sql,.*,FAILED" "$TMP/work/logs/deployment_history.csv"; check "failure in history log" $?

# 5 re-run: applied skip, failed retries and fails again, 03 still NOT_RUN
out="$(run --group prod --yes 2>&1)"; rc=$?
echo "$out" | grep -q "applied=0 skipped=4 failed=1 not_run=1"; check "re-run skips applied, retries failed" $?

# 6 fix script 02 -> checksum changed; srv1 re-deploys changed, srv2 applies 02+03
printf 'CREATE TABLE b(id int);\n' > "$TMP/scripts/02_b.sql"
out="$(run --group prod --yes 2>&1)"; rc=$?
[ "$rc" -eq 0 ]; check "exit 0 after fix" $?
echo "$out" | grep -q "CHANGED"; check "changed checksum shown in plan" $?
echo "$out" | grep -q "applied=3 skipped=3 failed=0"; check "resume after fix counts" $?

# 7 nothing left to deploy
out="$(run --group prod --yes 2>&1)"; rc=$?
echo "$out" | grep -q "Nothing to deploy" && [ "$rc" -eq 0 ]; check "nothing-to-deploy run" $?

# 8 --force re-deploys everything
out="$(run --group prod --yes --force 2>&1)"
echo "$out" | grep -q "applied=6 skipped=0 failed=0"; check "force re-deploy" $?

# 9 connection failure continues to other servers
out="$(run --yes --force 2>&1)"; rc=$?
echo "$out" | grep -q "CONNECTION FAILED" && [ "$rc" -eq 1 ]; check "connection failure, others continue" $?

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
