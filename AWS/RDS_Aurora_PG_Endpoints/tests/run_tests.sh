#!/usr/bin/env bash
# Author: Manideep Grandhi
#
# tests/run_tests.sh - tests for aurora_pg_endpoints_report.sh with a mock AWS CLI (tests/mock/aws).
# No AWS account is used. Works on Linux and in Git Bash on Windows.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TOOL="$HERE/.."
SCRIPT="$TOOL/aurora_pg_endpoints_report.sh"
CONF="$TOOL/aurora_pg_endpoints_report.conf"
export PATH="$HERE/mock:$PATH"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/aurora_pg_tests.XXXXXX")"   # kept after the run (nothing is deleted)
pass=0; fail=0
ok()   { pass=$((pass+1)); echo "PASS: $*"; }
bad()  { fail=$((fail+1)); echo "FAIL: $*"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

csv="$OUT/all.csv"
"$SCRIPT" --config "$CONF" -o "$OUT/reports" >"$OUT/stdout.txt" 2>"$OUT/stderr.txt"; rc=$?
check "run exits 0" "[[ $rc -eq 0 ]]"
f="$(ls "$OUT/reports"/*.csv 2>/dev/null | head -1)"
check "report file written" "[[ -s '$f' ]]"
check "full output path printed at the end" "grep -q '^CSV report: /.*\.csv$' '$OUT/stdout.txt'"
cp "$f" "$csv"

# header first, 26 columns in the agreed order
expected='"account_id","account_name","region","cluster_id","engine_version","status","writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances","global_cluster_id","global_role","endpoint_writable","remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role","remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable","notes"'
check "header row is first" "[[ \"\$(head -1 '$csv' | tr -d '\r')\" == \"\$expected\" ]]"
check "every row has 26 columns" "python3 -c 'import csv,sys; rows=list(csv.reader(open(sys.argv[1], newline=\"\"))); sys.exit(0 if all(len(r)==26 for r in rows) else 1)' '$csv'"
n=$(( $(wc -l <"$csv") - 1 ))
check "9 Aurora PostgreSQL clusters (mysql / postgres engines left out)" "[[ $n -eq 9 ]]"
check "no aurora-mysql or postgres rows" "! grep -q 'prod-mysql-use1\|legacy-pg-use1' '$csv'"

# col CLUSTER COLUMN: value of one column of the row for that cluster
col() { python3 - "$csv" "$1" "$2" <<'PY'
import csv, sys
for r in csv.DictReader(open(sys.argv[1], newline="")):
    if r["cluster_id"] == sys.argv[2]:
        print(r[sys.argv[3]]); break
PY
}

order="$(python3 -c 'import csv,sys; print(" ".join(r["cluster_id"] for r in csv.DictReader(open(sys.argv[1], newline=""))))' "$csv")"
check "sort: global groups by id, primary first, secondaries by region, standalones last by account/region/cluster" \
  "[[ '$order' == 'prod-crm-use1 prod-crm-euw1 prod-crm-usw2 prod-pay-use1 prod-pay-usw2 qa-billing-use1 dev-app-cluster prod-orders-aps1 qa-single-node' ]]"

check "standalone: global columns blank, role standalone" "[[ \"\$(col dev-app-cluster global_role)\" == standalone && -z \"\$(col dev-app-cluster global_cluster_id)\" ]]"
check "3 readers counted" "[[ \"\$(col prod-orders-aps1 reader_count)\" == 3 && \"\$(col prod-orders-aps1 writer_count)\" == 1 ]]"
check "0 readers counted" "[[ \"\$(col qa-single-node reader_count)\" == 0 && \"\$(col qa-single-node total_instances)\" == 1 ]]"
check "global primary: role primary, remote is the secondary" "[[ \"\$(col prod-pay-use1 global_role)\" == primary && \"\$(col prod-pay-use1 remote_cluster_id)\" == prod-pay-usw2 && \"\$(col prod-pay-use1 remote_account_id)\" == 222222222222 ]]"
check "global secondary: writer_count 0, endpoint_writable no, remote is the primary" "[[ \"\$(col prod-pay-usw2 global_role)\" == secondary && \"\$(col prod-pay-usw2 writer_count)\" == 0 && \"\$(col prod-pay-usw2 reader_count)\" == 2 && \"\$(col prod-pay-usw2 endpoint_writable)\" == no && \"\$(col prod-pay-usw2 remote_cluster_id)\" == prod-pay-use1 && \"\$(col prod-pay-usw2 remote_writer_count)\" == 1 ]]"
check "secondary note says writer endpoint is read-only" "col prod-pay-usw2 notes | grep -q 'read-only unless promoted'"
check "two remote secondaries: '; '-separated, same order" "[[ \"\$(col prod-crm-use1 remote_count)\" == 2 && \"\$(col prod-crm-use1 remote_region)\" == 'eu-west-1; us-west-2' && \"\$(col prod-crm-use1 remote_cluster_id)\" == 'prod-crm-euw1; prod-crm-usw2' && \"\$(col prod-crm-use1 remote_writer_count)\" == '0; 0' ]]"
check "secondary lists its primary and the other secondary as remotes" "[[ \"\$(col prod-crm-euw1 remote_cluster_id)\" == 'prod-crm-use1; prod-crm-usw2' && \"\$(col prod-crm-euw1 remote_global_role)\" == 'primary; secondary' ]]"
check "remote account without profile: details from global cluster API, note" "[[ \"\$(col qa-billing-use1 remote_account_id)\" == 444444444444 && \"\$(col qa-billing-use1 remote_cluster_id)\" == bill-euc1 && -z \"\$(col qa-billing-use1 remote_writer_endpoint)\" ]] && col qa-billing-use1 notes | grep -q 'no AWS profile for that account'"
check "Excel-safe: leading-zero account written as =\"000123456789\"" "grep -q '^\"=\"\"000123456789\"\"\",' '$csv'"
check "account name from conf" "[[ \"\$(col dev-app-cluster account_name)\" == dev-sandbox ]]"
check "sample CSV in samples/ matches this run" "diff -q '$csv' '$TOOL/samples/aurora_pg_endpoints_sample.csv' >/dev/null"

# CRLF from a Windows aws.exe is stripped
MOCK_CRLF=1 "$SCRIPT" --config "$CONF" -o '' >"$OUT/crlf.csv" 2>/dev/null
check "CRLF aws output gives the same CSV, no CR" "cmp -s '$OUT/crlf.csv' '$csv' && ! grep -q '\$'\r '$OUT/crlf.csv'"

# filters
"$SCRIPT" --config "$CONF" -o '' -r us-east-1 2>/dev/null >"$OUT/region.csv"
python3 -c 'import csv,sys; rows=list(csv.DictReader(open(sys.argv[1], newline=""))); print(len(rows), all(r["region"]=="us-east-1" for r in rows))' "$OUT/region.csv" >"$OUT/n_region.txt"
check "-r us-east-1 lists only us-east-1 clusters (4)" "[[ \"\$(cat '$OUT/n_region.txt')\" == '4 True' ]]"
"$SCRIPT" --config "$CONF" -o '' -i 'prod-pay-*' 2>/dev/null | awk 'END{print NR-1}' >"$OUT/n_id.txt"
check "-i prod-pay-* lists 2 clusters" "[[ \"\$(cat '$OUT/n_id.txt')\" == 2 ]]"
"$SCRIPT" --config "$CONF" -o '' -P nonprod 2>/dev/null >"$OUT/nonprod.csv"
check "-P nonprod: only that account's clusters" "[[ \"\$(awk 'END{print NR-1}' '$OUT/nonprod.csv')\" == 2 ]]"

# settings checks
"$SCRIPT" --config "$CONF" --check-config >/dev/null 2>&1; check "--check-config exits 0" "[[ $? -eq 0 ]]"
"$SCRIPT" --config "$CONF" --bogus >/dev/null 2>&1; check "unknown option exits 1" "[[ $? -eq 1 ]]"
grep -v '^parallel=' "$CONF" >"$OUT/missing.conf"
"$SCRIPT" --config "$OUT/missing.conf" --check-config >/dev/null 2>&1; check "missing setting exits 1" "[[ $? -eq 1 ]]"
"$SCRIPT" --config "$OUT/none.conf" --check-config >/dev/null 2>&1; check "missing conf file exits 1" "[[ $? -eq 1 ]]"
PATH="/usr/bin:/bin" bash -c "command -v aws" >/dev/null 2>&1 && echo "(note: real aws on PATH; missing-aws test skipped)" || {
  PATH="/usr/bin:/bin" "$SCRIPT" --config "$CONF" -o '' >/dev/null 2>&1; check "missing aws exits 2" "[[ $? -eq 2 ]]"; }
check "author line is in the script, not in the CSV" "[[ \"\$(sed -n 2p '$SCRIPT')\" == '# Author: Manideep Grandhi' ]] && ! grep -qi 'author' '$csv'"

echo
echo "Passed: $pass  Failed: $fail  (work folder: $OUT)"
[[ $fail -eq 0 ]]
