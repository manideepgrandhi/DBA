#!/usr/bin/env bash
# Offline tests with a fake psql. No real server is contacted.
set -u
cd "$(dirname "$0")/.." || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

cat > "$TMP/bin/psql" <<'STUB'
#!/usr/bin/env bash
# Fake psql: srv-5434 only answers on 5434, badhost never answers.
host=""; port=""; sql=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h) host="$2"; shift 2 ;;
    -p) port="$2"; shift 2 ;;
    -U|-d) shift 2 ;;
    -Atqc) sql="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "${PW_MARKER:-}" ] && printf '%s' "${PGPASSWORD:-}" > "$PW_MARKER"
[ -n "${OPTS_MARKER:-}" ] && printf '%s' "${PGOPTIONS:-}" > "$OPTS_MARKER"
if [ "$host" = "flaky" ] && [ "$sql" = "SELECT 1" ]; then
  n=$(cat "${FLAKY_COUNTER:-/dev/null}" 2>/dev/null || echo 0)
  n=$((n + 1)); printf '%s' "$n" > "${FLAKY_COUNTER:-/dev/null}"
  if [ "$n" -lt 3 ]; then echo "connection reset" >&2; exit 1; fi
fi
if [ "$host" = "badhost" ]; then echo "could not connect" >&2; exit 1; fi
if [ "$host" = "srv-5434" ] && [ "$port" != "5434" ]; then
  echo "connection refused" >&2; exit 1
fi
case "$sql" in
  "SELECT 1") echo 1 ;;
  *"HEADER true"*) printf 'server,port,database,status,answer\n%s,%s,postgres,OK,42\n' "$host" "$port" ;;
  *"HEADER false"*) printf '%s,%s,postgres,OK,42\n' "$host" "$port" ;;
  *) echo "unexpected SQL: $sql" >&2; exit 1 ;;
esac
STUB
chmod +x "$TMP/bin/psql"
export PATH="$TMP/bin:$PATH"

fail=0
check() { # $1 description, $2 condition result
  if [ "$2" -eq 0 ]; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi
}

bash -n pg_fleet_query.sh; check "syntax" $?
command -v shellcheck >/dev/null 2>&1 && { shellcheck pg_fleet_query.sh; check "shellcheck" $?; }

cat > "$TMP/servers.txt" <<'EOF'
# comment line
srv-5432
srv-5434
badhost
srv-fixed:5434
EOF

bash pg_fleet_query.sh --servers "$TMP/servers.txt" --query "SELECT 42 AS answer" \
  --output "$TMP/out.csv" --retry-delay 0 --log-dir "$TMP/logs" > "$TMP/run.log" 2>&1
[ $? -ne 0 ]; check "exit non-zero when a server fails" $?
grep -q '^server,port,database,status,answer$' "$TMP/out.csv"; check "CSV header once" $?
[ "$(grep -c '^server,' "$TMP/out.csv")" -eq 1 ]; check "header not repeated" $?
grep -q '^srv-5432,5432,postgres,OK,42$' "$TMP/out.csv"; check "5432 server on 5432" $?
grep -q '^srv-5434,5434,postgres,OK,42$' "$TMP/out.csv"; check "auto-fallback to 5434" $?
grep -q '^srv-fixed,5434,postgres,OK,42$' "$TMP/out.csv"; check "explicit port respected" $?
grep -q 'badhost' "$TMP/out.errors.csv"; check "failure recorded in errors CSV" $?
grep -q '3 OK, 1 failed' "$TMP/run.log"; check "summary counts" $?

bash pg_fleet_query.sh --servers "$TMP/servers.txt" --query "SELECT 1" --dry-run > "$TMP/dry.log" 2>&1
check "dry-run exits 0" $?
grep -q 'DRY-RUN srv-5434 port=auto(5432 5434)' "$TMP/dry.log"; check "dry-run shows auto ports" $?

bash pg_fleet_query.sh --help > /dev/null 2>&1; check "--help" $?
bash pg_fleet_query.sh --version | grep -q '1.2.0'; check "--version" $?
bash pg_fleet_query.sh --servers "$TMP/missing.txt" --query "SELECT 1" > /dev/null 2>&1
[ $? -ne 0 ]; check "missing servers file fails" $?

# --- email with attachments + password file / prompt ---
cat > "$TMP/bin/sendmail" <<'STUB'
#!/usr/bin/env bash
cat > "${MAIL_CAPTURE:-/dev/null}"
STUB
cat > "$TMP/bin/mailx" <<'STUB'
#!/usr/bin/env bash
{ printf 'ARGS: %s\n' "$*"; cat; } > "${MAIL_CAPTURE:-/dev/null}"
STUB
chmod +x "$TMP/bin/sendmail" "$TMP/bin/mailx"
printf 'file-secret\n' > "$TMP/pw.txt"; chmod 600 "$TMP/pw.txt"
MAIL_CAPTURE="$TMP/mail.txt" PW_MARKER="$TMP/pw_seen.txt" \
  bash pg_fleet_query.sh --servers "$TMP/servers.txt" --query "SELECT 42 AS answer" \
  --output "$TMP/out2.csv" --retry-delay 0 --log-dir "$TMP/logs" --email dba@example.com \
  --password-file "$TMP/pw.txt" > "$TMP/run2.log" 2>&1
grep -q 'Content-Disposition: attachment; filename="out2.csv"' "$TMP/mail.txt"
check "email attaches results CSV" $?
grep -q 'Content-Disposition: attachment; filename="out2.errors.csv"' "$TMP/mail.txt"
check "email attaches errors CSV" $?
grep -q 'To: dba@example.com' "$TMP/mail.txt"; check "email recipient" $?
[ "$(cat "$TMP/pw_seen.txt")" = "file-secret" ]; check "password file reaches psql" $?
grep -q 'file-secret' "$TMP/run2.log" "$TMP/mail.txt" && pw_leak=1 || pw_leak=0
[ "$pw_leak" -eq 0 ]; check "password never logged or emailed" $?

printf 'prompt-secret\n' | PW_MARKER="$TMP/pw_seen2.txt" setsid bash pg_fleet_query.sh \
  --servers "$TMP/servers.txt" --query "SELECT 42 AS answer" \
  --output "$TMP/out3.csv" --retry-delay 0 --log-dir "$TMP/logs" --password-prompt > "$TMP/run3.log" 2>&1
[ "$(cat "$TMP/pw_seen2.txt" 2>/dev/null)" = "prompt-secret" ]
check "password prompt reaches psql" $?

MAIL_CAPTURE="$TMP/mail2.txt" bash pg_fleet_query.sh --test-email \
  --email dba@example.com > /dev/null 2>&1
grep -q 'test email' "$TMP/mail2.txt"; check "--test-email with --email" $?

# --- v1.2: timeout, read-only guard, retry, groups, execution log ---
bash pg_fleet_query.sh --servers "$TMP/servers.txt" --query "UPDATE t SET x=1" \
  --log-dir "$TMP/logs" > "$TMP/guard.log" 2>&1
[ $? -ne 0 ]; check "read-only guard blocks UPDATE" $?
grep -q 'read-only guard' "$TMP/guard.log"; check "guard message" $?
bash pg_fleet_query.sh --servers "$TMP/servers.txt" \
  --query "WITH x AS (DELETE FROM t RETURNING *) SELECT * FROM x" \
  --log-dir "$TMP/logs" > /dev/null 2>&1
[ $? -ne 0 ]; check "guard blocks data-modifying CTE" $?
bash pg_fleet_query.sh --servers "$TMP/servers.txt" --query "SELECT 'delete me' AS note" \
  --dry-run --log-dir "$TMP/logs" > /dev/null 2>&1
check "guard allows keyword inside string literal" $?

cat > "$TMP/group_servers.txt" <<'EOF'
srv-5432,5432,postgres,postgres,group=prod+critical
srv-5434,5434,postgres,postgres,group=uat
flaky,5432,postgres,postgres,group=prod
EOF
FLAKY_COUNTER="$TMP/flaky.count" OPTS_MARKER="$TMP/opts.txt" \
MAIL_CAPTURE="$TMP/mail3.txt" \
  bash pg_fleet_query.sh --servers "$TMP/group_servers.txt" --group prod \
  --query "SELECT 42 AS answer" --output "$TMP/out4.csv" \
  --retry 2 --retry-delay 0 --statement-timeout 30s \
  --email dba@example.com --log-dir "$TMP/logs" > "$TMP/run4.log" 2>&1
check "group+retry run exits 0" $?
grep -q '^srv-5432,' "$TMP/out4.csv"; check "group prod includes srv-5432" $?
grep -q '^flaky,' "$TMP/out4.csv"; check "flaky succeeds after retries" $?
grep -q 'srv-5434' "$TMP/out4.csv" && uat_leak=1 || uat_leak=0
[ "$uat_leak" -eq 0 ]; check "group prod excludes uat" $?
grep -q 'statement_timeout=30s' "$TMP/opts.txt"; check "statement timeout passed to psql" $?
grep -q 'default_transaction_read_only=on' "$TMP/opts.txt"; check "read-only session enforced" $?
ls "$TMP"/logs/pg_fleet_query_*.log > /dev/null 2>&1; check "execution log written" $?
grep -lq 'SELECT 42 AS answer' "$TMP"/logs/pg_fleet_query_*.log
check "execution log records query" $?
grep -lq 'OK     flaky' "$TMP"/logs/pg_fleet_query_*.log
check "execution log records per-server result" $?
grep -q 'Content-Disposition: attachment; filename="pg_fleet_query_' "$TMP/mail3.txt"
check "execution log attached to email" $?

[ "$fail" -eq 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
