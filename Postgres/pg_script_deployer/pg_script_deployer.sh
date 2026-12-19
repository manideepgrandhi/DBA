#!/usr/bin/env bash
# pg_script_deployer.sh - deploy the same set of psql scripts to many
# PostgreSQL / Aurora servers, in filename order, every week.
#
# No tracking table is created on any server. Deployment history is kept
# only in a local log (logs/deployment_history.csv): a script already
# recorded as APPLIED on a server with the same checksum is skipped on
# re-run, so fixing a failure and re-running resumes where it stopped.
# A script whose checksum changed since it was applied is shown as
# CHANGED and deployed again only after the approval gate.
#
# Servers: servers.txt (auto-picked next to the script, then current
# folder). Ports auto-detected 5432 then 5434 unless given per server.
# Scripts: *.sql in scripts/ (auto-picked the same way), filename order.
# Password: prompt > password file > PGPASSWORD > ~/.pgpass. Never logged.
set -u

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Defaults, overridden by pg_script_deployer.conf, then by flags.
ports="5432 5434"
default_database="postgres"
default_user="${PGUSER:-postgres}"
connect_timeout="5"
sslmode="prefer"
output_dir="."
email_to=""
attach_report="true"
password_file=""
statement_timeout="0"
single_transaction="true"
log_dir="logs"
log_retention_days="90"
execution_log="true"

servers_file=""
scripts_dir=""
dry_run=0
assume_yes=0
force=0
no_email=0
test_email=0
password_prompt=0
no_attach=0
group_filter=""
no_log=0

usage() {
  cat <<'EOF'
Usage: pg_script_deployer.sh [options]

Deploys every *.sql file in scripts/ (filename order) to every server
in servers.txt. Same scripts to every server. A failure stops the
remaining scripts on that server but continues with the other servers.
No tracking table is created anywhere: history lives in the local log
logs/deployment_history.csv, and already-applied scripts (same
checksum) are skipped on re-run unless --force is given.

Options:
  --servers FILE    Server list (default: servers.txt next to the
                    script, then in the current folder)
  --scripts-dir DIR Folder of .sql files (default: scripts/ next to
                    the script, then in the current folder)
  --group NAME      Only servers tagged group=NAME (repeatable)
  --dry-run         Show the deployment plan, connect to nothing
  --yes             Skip the approval prompt (for cron)
  --force           Re-deploy even scripts already recorded APPLIED
  --database DB     Default database (conf: default_database)
  --user USER       Default user (conf: default_user)
  --ports "P1 P2"   Ports to try in order (default: "5432 5434")
  --statement-timeout TIME
                    Per-script statement timeout, 0=off (default 0)
  --no-single-transaction
                    Do not wrap each script in one transaction
  --email ADDR      Summary email recipient (overrides conf email_to)
  --no-email        Do not send the summary email
  --no-attach       Do not attach report/log to the summary email
  --test-email      Send only a test summary email and exit
  --password-file FILE
                    Read the password from a protected file (chmod 600)
  --password-prompt Prompt for the password once, hidden input
  --no-log          Do not write the execution log for this run
  --log-dir DIR     Log/history folder (default: logs)
  --version         Print version
  -h, --help        This help

servers.txt format, one per line (# comments and blank lines ignored):
  host
  host:5434
  host,5434,appdb,app_user
  host appdb
  host group=prod
  host group=prod+critical
EOF
}

die() { echo "ERROR: $*" >&2; exit 2; }

# ---------- conf ----------
load_conf() {
  local conf="" cand key val
  for cand in "$SCRIPT_DIR/pg_script_deployer.conf" "./pg_script_deployer.conf"; do
    [ -f "$cand" ] && { conf="$cand"; break; }
  done
  [ -n "$conf" ] || return 0
  while IFS='=' read -r key val || [ -n "$key" ]; do
    key="$(echo "$key" | tr -d ' \t\r')"
    val="$(echo "${val:-}" | sed 's/^[ \t]*//;s/[ \t\r]*$//;s/^"//;s/"$//')"
    case "$key" in
      ''|'#'*) ;;
      ports|default_database|default_user|connect_timeout|sslmode|output_dir|email_to|attach_report|password_file|statement_timeout|single_transaction|log_dir|log_retention_days|execution_log)
        printf -v "$key" '%s' "$val" ;;
      *) echo "WARN: unknown conf key '$key' in $conf (ignored)" >&2 ;;
    esac
  done < "$conf"
}
load_conf

# ---------- flags ----------
while [ $# -gt 0 ]; do
  case "$1" in
    --servers) servers_file="${2:?}"; shift 2 ;;
    --scripts-dir) scripts_dir="${2:?}"; shift 2 ;;
    --group) group_filter="${group_filter:+$group_filter,}$2"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --yes) assume_yes=1; shift ;;
    --force) force=1; shift ;;
    --database) default_database="${2:?}"; shift 2 ;;
    --user) default_user="${2:?}"; shift 2 ;;
    --ports) ports="${2:?}"; shift 2 ;;
    --statement-timeout) statement_timeout="${2:?}"; shift 2 ;;
    --no-single-transaction) single_transaction="false"; shift ;;
    --email) email_to="${2:?}"; shift 2 ;;
    --no-email) no_email=1; shift ;;
    --no-attach) no_attach=1; shift ;;
    --test-email) test_email=1; shift ;;
    --password-file) password_file="${2:?}"; shift 2 ;;
    --password-prompt) password_prompt=1; shift ;;
    --no-log) no_log=1; shift ;;
    --log-dir) log_dir="${2:?}"; shift 2 ;;
    --version) echo "pg_script_deployer $VERSION"; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

command -v psql >/dev/null 2>&1 || die "psql not found in PATH"

# ---------- helpers ----------
csv_escape() { printf '"%s"' "$(printf '%s' "$1" | sed 's/"/""/g')"; }
now_ts() { date '+%Y-%m-%d %H:%M:%S'; }
file_checksum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else cksum "$1" | awk '{print $1"-"$2}'; fi
}

RUN_ID="$(date '+%Y%m%d_%H%M%S')"
mkdir -p "$log_dir" "$output_dir" || die "cannot create log/output folders"
HISTORY_FILE="$log_dir/deployment_history.csv"
REPORT_FILE="$output_dir/deployment_report_${RUN_ID}.csv"
LOG_FILE="$log_dir/pg_script_deployer_${RUN_ID}.log"
[ "$execution_log" = "true" ] && [ "$no_log" -eq 0 ] || LOG_FILE="/dev/null"

log() { echo "$*" | tee -a "$LOG_FILE"; }

# log retention (execution logs only; history is never deleted)
if [ "$log_retention_days" -gt 0 ] 2>/dev/null; then
  find "$log_dir" -name 'pg_script_deployer_*.log' -type f -mtime +"$log_retention_days" -delete 2>/dev/null || true
fi

# ---------- email ----------
send_email() {
  # $1 subject, $2 body; attaches report + log when enabled and present
  [ "$no_email" -eq 1 ] && return 0
  [ -n "$email_to" ] || return 0
  local subject="$1" body="$2" attach=()
  if [ "$attach_report" = "true" ] && [ "$no_attach" -eq 0 ]; then
    [ -f "$REPORT_FILE" ] && attach+=("$REPORT_FILE")
    [ "$LOG_FILE" != "/dev/null" ] && [ -f "$LOG_FILE" ] && attach+=("$LOG_FILE")
  fi
  if [ "${#attach[@]}" -gt 0 ] && command -v sendmail >/dev/null 2>&1; then
    local boundary="pgdeployer_${RUN_ID}_$$" f
    {
      echo "To: $email_to"
      echo "Subject: $subject"
      echo "MIME-Version: 1.0"
      echo "Content-Type: multipart/mixed; boundary=\"$boundary\""
      echo
      echo "--$boundary"
      echo "Content-Type: text/plain; charset=utf-8"
      echo
      echo "$body"
      for f in "${attach[@]}"; do
        echo "--$boundary"
        echo "Content-Type: text/plain; name=\"$(basename "$f")\""
        echo "Content-Disposition: attachment; filename=\"$(basename "$f")\""
        echo "Content-Transfer-Encoding: base64"
        echo
        base64 "$f"
      done
      echo "--$boundary--"
    } | sendmail -t 2>/dev/null && return 0
    echo "WARN: sendmail failed, trying mailx" >&2
  fi
  if command -v mailx >/dev/null 2>&1; then
    printf '%s\n' "$body" | mailx -s "$subject" "$email_to" 2>/dev/null && return 0
  fi
  echo "WARN: could not send summary email to $email_to" >&2
  return 0
}

if [ "$test_email" -eq 1 ]; then
  [ -n "$email_to" ] || die "--test-email needs --email or email_to in conf"
  send_email "pg_script_deployer test email" "Test summary email from pg_script_deployer $VERSION on $(hostname) at $(now_ts). No scripts were deployed."
  echo "Test email sent to $email_to (if a mail transport is available)."
  exit 0
fi

# ---------- password ----------
password_source="pgpass"
if [ "$password_prompt" -eq 1 ]; then
  printf 'Password for %s: ' "$default_user" >&2
  IFS= read -r -s _pw; echo >&2
  PGPASSWORD="$_pw"; export PGPASSWORD; unset _pw
  password_source="prompt"
elif [ -n "$password_file" ]; then
  [ -f "$password_file" ] || die "password file not found: $password_file"
  perms="$(stat -c '%a' "$password_file" 2>/dev/null || stat -f '%Lp' "$password_file" 2>/dev/null || echo '?')"
  case "$perms" in 600|400) ;; *) echo "WARN: password file permissions are $perms, recommend chmod 600" >&2 ;; esac
  IFS= read -r PGPASSWORD < "$password_file" || die "password file is empty: $password_file"
  export PGPASSWORD
  password_source="password file"
elif [ -n "${PGPASSWORD:-}" ]; then
  password_source="PGPASSWORD"
fi

# ---------- inputs ----------
if [ -z "$servers_file" ]; then
  for cand in "$SCRIPT_DIR/servers.txt" "./servers.txt"; do
    [ -f "$cand" ] && { servers_file="$cand"; break; }
  done
fi
[ -n "$servers_file" ] && [ -f "$servers_file" ] || die "servers.txt not found (use --servers FILE)"

if [ -z "$scripts_dir" ]; then
  for cand in "$SCRIPT_DIR/scripts" "./scripts"; do
    [ -d "$cand" ] && { scripts_dir="$cand"; break; }
  done
fi
[ -n "$scripts_dir" ] && [ -d "$scripts_dir" ] || die "scripts folder not found (use --scripts-dir DIR)"

SCRIPTS=()
while IFS= read -r f; do SCRIPTS+=("$f"); done <<EOF
$(find "$scripts_dir" -maxdepth 1 -name '*.sql' -type f | sort)
EOF
[ "${#SCRIPTS[@]}" -gt 0 ] || die "no .sql files in $scripts_dir"

# servers: parallel arrays
S_HOST=(); S_PORT=(); S_DB=(); S_USER=(); S_GROUP=()
while IFS= read -r line || [ -n "$line" ]; do
  line="$(echo "$line" | sed 's/#.*$//;s/^[ \t]*//;s/[ \t\r]*$//')"
  [ -n "$line" ] || continue
  host=""; port=""; db="$default_database"; user="$default_user"; grp=""
  # shellcheck disable=SC2086
  set -- $line
  first="$1"; shift
  for tok in "$@"; do
    case "$tok" in
      group=*) grp="${tok#group=}" ;;
      *) db="$tok" ;;
    esac
  done
  case "$first" in
    *,*)
      host="$(echo "$first" | cut -d, -f1)"
      port="$(echo "$first" | cut -d, -f2)"
      v="$(echo "$first" | cut -d, -f3)"; [ -n "$v" ] && db="$v"
      v="$(echo "$first" | cut -d, -f4)"; [ -n "$v" ] && user="$v"
      ;;
    *:*)
      host="${first%%:*}"; port="${first##*:}" ;;
    *)
      host="$first" ;;
  esac
  if [ -n "$group_filter" ]; then
    keep=0
    old_ifs="$IFS"; IFS=','
    for want in $group_filter; do
      case "+$grp+" in *"+$want+"*) keep=1 ;; esac
    done
    IFS="$old_ifs"
    [ "$keep" -eq 1 ] || continue
  fi
  S_HOST+=("$host"); S_PORT+=("$port"); S_DB+=("$db"); S_USER+=("$user"); S_GROUP+=("$grp")
done < "$servers_file"
[ "${#S_HOST[@]}" -gt 0 ] || die "no servers selected from $servers_file"

# ---------- history (local log only, no server table) ----------
# history columns: run_id,finished_at,server,database,script,checksum,status,duration_s
history_status() {
  # $1 server $2 db $3 script $4 checksum -> APPLIED / CHANGED / NEW
  [ -f "$HISTORY_FILE" ] || { echo "NEW"; return; }
  awk -F, -v s="$1" -v d="$2" -v n="$3" -v c="$4" '
    NR>1 && $3==s && $4==d && $5==n && $7=="APPLIED" { found=1; if ($6==c) same=1 }
    END { if (same) print "APPLIED"; else if (found) print "CHANGED"; else print "NEW" }' "$HISTORY_FILE"
}

# ---------- plan display ----------
log "pg_script_deployer $VERSION  run $RUN_ID  $(now_ts)  by $(whoami)@$(hostname)"
log "Servers file: $servers_file   Scripts folder: $scripts_dir   Password source: $password_source"
log ""
log "Deployment plan (same scripts to every server, filename order):"
plan_rows=0; skip_rows=0
for i in "${!S_HOST[@]}"; do
  log "  ${S_HOST[$i]}  db=${S_DB[$i]} user=${S_USER[$i]}${S_GROUP[$i]:+ group=${S_GROUP[$i]}}"
  for f in "${SCRIPTS[@]}"; do
    name="$(basename "$f")"; sum="$(file_checksum "$f")"
    st="$(history_status "${S_HOST[$i]}" "${S_DB[$i]}" "$name" "$sum")"
    if [ "$st" = "APPLIED" ] && [ "$force" -eq 0 ]; then
      log "      SKIP     $name (already applied, same checksum)"
      skip_rows=$((skip_rows+1))
    elif [ "$st" = "CHANGED" ]; then
      log "      DEPLOY   $name (CHANGED since last applied - will re-deploy)"
      plan_rows=$((plan_rows+1))
    else
      log "      DEPLOY   $name"
      plan_rows=$((plan_rows+1))
    fi
  done
done
log ""
log "Plan: $plan_rows deployment(s), $skip_rows skip(s), across ${#S_HOST[@]} server(s) x ${#SCRIPTS[@]} script(s)."

if [ "$dry_run" -eq 1 ]; then
  log "Dry run: nothing connected, nothing deployed."
  exit 0
fi
if [ "$plan_rows" -eq 0 ]; then
  log "Nothing to deploy. All scripts already applied everywhere (use --force to re-deploy)."
  send_email "pg_script_deployer: nothing to deploy ($RUN_ID)" "Run $RUN_ID at $(now_ts): all ${#SCRIPTS[@]} script(s) already applied on all ${#S_HOST[@]} server(s). Nothing deployed."
  exit 0
fi

# ---------- approval gate ----------
if [ "$assume_yes" -eq 0 ]; then
  printf 'Deploy %s script run(s) as shown above? [y/N] ' "$plan_rows"
  read -r answer
  case "$answer" in
    y|Y|yes|YES) ;;
    *) log "Declined at approval gate. Nothing deployed."
       send_email "pg_script_deployer: deployment declined ($RUN_ID)" "Run $RUN_ID at $(now_ts) was declined at the approval gate. Nothing was deployed."
       exit 0 ;;
  esac
fi

# ---------- deploy ----------
[ -f "$HISTORY_FILE" ] || echo "run_id,finished_at,server,database,script,checksum,status,duration_s" > "$HISTORY_FILE"
echo "server,port,database,script,status,duration_s,error" > "$REPORT_FILE"

applied=0; skipped=0; failed=0; not_run=0
export PGAPPNAME="pg_script_deployer"
export PGCONNECT_TIMEOUT="$connect_timeout"
export PGSSLMODE="$sslmode"
pgoptions=""
[ "$statement_timeout" != "0" ] && pgoptions="-c statement_timeout=$statement_timeout"

for i in "${!S_HOST[@]}"; do
  host="${S_HOST[$i]}"; db="${S_DB[$i]}"; user="${S_USER[$i]}"
  # port probe
  try_ports="${S_PORT[$i]:-$ports}"
  chosen_port=""
  for p in $try_ports; do
    if PGOPTIONS="$pgoptions" psql -X -q -t -A -h "$host" -p "$p" -U "$user" -d "$db" \
         -v ON_ERROR_STOP=1 -c "SELECT 1" >/dev/null 2>>"$LOG_FILE"; then
      chosen_port="$p"; break
    fi
  done
  if [ -z "$chosen_port" ]; then
    log "[$host] CONNECTION FAILED on port(s): $try_ports - all scripts NOT_RUN, continuing with other servers"
    for f in "${SCRIPTS[@]}"; do
      name="$(basename "$f")"
      echo "$(csv_escape "$host"),,$(csv_escape "$db"),$(csv_escape "$name"),NOT_RUN,0,$(csv_escape "connection failed")" >> "$REPORT_FILE"
      not_run=$((not_run+1))
    done
    failed=$((failed+1))
    continue
  fi
  log "[$host:$chosen_port/$db] connected"
  server_failed=0
  for f in "${SCRIPTS[@]}"; do
    name="$(basename "$f")"; sum="$(file_checksum "$f")"
    st="$(history_status "$host" "$db" "$name" "$sum")"
    if [ "$server_failed" -eq 1 ]; then
      log "[$host] NOT_RUN  $name (earlier script failed on this server)"
      echo "$(csv_escape "$host"),$chosen_port,$(csv_escape "$db"),$(csv_escape "$name"),NOT_RUN,0,$(csv_escape "earlier script failed")" >> "$REPORT_FILE"
      not_run=$((not_run+1)); continue
    fi
    if [ "$st" = "APPLIED" ] && [ "$force" -eq 0 ]; then
      log "[$host] SKIP     $name (already applied)"
      echo "$(csv_escape "$host"),$chosen_port,$(csv_escape "$db"),$(csv_escape "$name"),SKIPPED,0," >> "$REPORT_FILE"
      skipped=$((skipped+1)); continue
    fi
    start_s="$(date +%s)"
    txn_flag=""; [ "$single_transaction" = "true" ] && txn_flag="--single-transaction"
    # shellcheck disable=SC2086
    out="$(PGOPTIONS="$pgoptions" psql -X -h "$host" -p "$chosen_port" -U "$user" -d "$db" \
            -v ON_ERROR_STOP=1 $txn_flag -f "$f" 2>&1)"
    rc=$?
    dur=$(( $(date +%s) - start_s ))
    if [ "$LOG_FILE" != "/dev/null" ]; then
      { echo "----- $host $name output -----"; echo "$out"; echo "----- end $name (rc=$rc) -----"; } >> "$LOG_FILE"
    fi
    if [ "$rc" -eq 0 ]; then
      log "[$host] APPLIED  $name (${dur}s)"
      echo "$RUN_ID,$(now_ts),$host,$db,$name,$sum,APPLIED,$dur" >> "$HISTORY_FILE"
      echo "$(csv_escape "$host"),$chosen_port,$(csv_escape "$db"),$(csv_escape "$name"),APPLIED,$dur," >> "$REPORT_FILE"
      applied=$((applied+1))
    else
      err="$(echo "$out" | grep -i 'ERROR' | head -1)"
      [ -n "$err" ] || err="$(echo "$out" | tail -1)"
      log "[$host] FAILED   $name (${dur}s): $err"
      log "[$host] remaining scripts on this server will be NOT_RUN; continuing with other servers"
      echo "$RUN_ID,$(now_ts),$host,$db,$name,$sum,FAILED,$dur" >> "$HISTORY_FILE"
      echo "$(csv_escape "$host"),$chosen_port,$(csv_escape "$db"),$(csv_escape "$name"),FAILED,$dur,$(csv_escape "$err")" >> "$REPORT_FILE"
      failed=$((failed+1)); server_failed=1
    fi
  done
done

log ""
log "Summary: applied=$applied skipped=$skipped failed=$failed not_run=$not_run"
log "Report: $REPORT_FILE"
log "History log: $HISTORY_FILE"
[ "$LOG_FILE" != "/dev/null" ] && log "Execution log: $LOG_FILE"
if [ "$failed" -gt 0 ]; then
  log "Fix the failed script(s) and re-run: already-applied scripts will skip automatically."
fi

send_email "pg_script_deployer: applied=$applied skipped=$skipped failed=$failed ($RUN_ID)" \
"Deployment run $RUN_ID finished $(now_ts) on $(hostname).
Servers: ${#S_HOST[@]}  Scripts: ${#SCRIPTS[@]}
Applied: $applied  Skipped: $skipped  Failed: $failed  Not run: $not_run
Report and execution log attached (when enabled)."

[ "$failed" -eq 0 ] && exit 0 || exit 1
