#!/usr/bin/env bash
# pg_fleet_query.sh - run one SQL query on many PostgreSQL / Aurora servers
# and save the combined result as one CSV.
#
# Servers come from servers.txt (auto-picked from the script folder, then
# the current folder). Ports are auto-detected: 5432 first, then 5434
# (configurable), unless a port is given per server.
# Password: ~/.pgpass (recommended), PGPASSWORD, --password-file, or
# --password-prompt. Precedence: prompt > password file > PGPASSWORD > pgpass.
# The password is never read from conf, logged, or put on a command line.
set -u

VERSION="1.2.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Defaults, overridden by pg_fleet_query.conf, then by flags.
ports="5432 5434"
default_database="postgres"
default_user="${PGUSER:-postgres}"
connect_timeout="5"
sslmode="prefer"
output_dir="."
email_to=""
attach_csv="true"
password_file=""
statement_timeout="60s"
retry_count="1"
retry_delay="5"
log_dir="logs"
log_retention_days="30"
execution_log="true"

servers_file=""
sql_file=""
query=""
output_file=""
dry_run=0
no_email=0
test_email=0
password_prompt=0
no_attach=0
allow_write=0
group_filter=""
no_log=0

usage() {
  cat <<'EOF'
Usage: pg_fleet_query.sh [options]

Runs one SELECT query on every server in servers.txt and writes one
combined CSV (server, port, database, status, then your query columns).
Failures go to <output>.errors.csv and do not stop the run.

Options:
  --servers FILE   Server list (default: servers.txt next to the script,
                   then in the current folder)
  --sql-file FILE  SQL file (default: query.sql next to the script,
                   then in the current folder)
  --query SQL      Query text instead of a SQL file
  --output FILE    CSV output (default: results_YYYYMMDD_HHMMSS.csv)
  --database DB    Default database (conf: default_database)
  --user USER      Default user (conf: default_user)
  --ports "P1 P2"  Ports to try in order (default: "5432 5434")
  --dry-run        List servers and the plan, connect to nothing
  --email ADDR     Summary email recipient (overrides conf email_to)
  --no-email       Do not send the summary email
  --no-attach      Do not attach the CSV files to the summary email
  --test-email     Send only a test summary email and exit
  --password-file FILE
                   Read the password from a protected file (chmod 600)
  --password-prompt
                   Prompt for the password once, hidden input
  --statement-timeout TIME
                   Per-query timeout, e.g. 30s, 2min, 0=off (default 60s)
  --allow-write    Allow non-SELECT queries (default: read-only guard on)
  --retry N        Retry a failed server N times (default 1, conf retry_count)
  --group NAME     Only servers tagged group=NAME in servers.txt
                   (repeatable, or comma-separated)
  --no-log         Do not write the execution log for this run
  --log-dir DIR    Execution log folder (default: logs)
  --retry-delay S  Seconds between retries (default 5)
  -h, --help       This help
  --version        Print version

servers.txt format, one server per line (# starts a comment):
  host
  host:5434
  host,5434,appdb,app_user
  host appdb
Fields after host are optional: port, database, user, in that order,
plus group=prod or group=prod+critical tags anywhere after the host.
A port given in the file is used as-is; otherwise ports are tried in
order until one connects.

Password, in precedence order: --password-prompt, --password-file
(conf: password_file), PGPASSWORD, then ~/.pgpass as psql normally does.
Never put the password itself in conf or servers.txt.
EOF
}

die() { echo "ERROR: $*" >&2; exit 2; }

# --- conf (whitelisted keys only, never sourced) ---
conf_file=""
for candidate in "$SCRIPT_DIR/pg_fleet_query.conf" "./pg_fleet_query.conf"; do
  [ -f "$candidate" ] && { conf_file="$candidate"; break; }
done
if [ -n "$conf_file" ]; then
  while IFS='=' read -r key value || [ -n "$key" ]; do
    key="$(echo "$key" | tr -d ' \t\r')"
    value="$(echo "$value" | sed 's/^[ \t]*//;s/[ \t\r]*$//')"
    case "$key" in
      ports|default_database|default_user|connect_timeout|sslmode|output_dir|email_to|attach_csv|password_file|statement_timeout|retry_count|retry_delay|log_dir|log_retention_days|execution_log)
        printf -v "$key" '%s' "$value" ;;
      ''|'#'*) ;;
      *) echo "WARN: ignoring unknown conf key: $key" >&2 ;;
    esac
  done < "$conf_file"
fi

# --- flags ---
while [ $# -gt 0 ]; do
  case "$1" in
    --servers) servers_file="${2:?--servers needs a file}"; shift 2 ;;
    --sql-file) sql_file="${2:?--sql-file needs a file}"; shift 2 ;;
    --query) query="${2:?--query needs SQL}"; shift 2 ;;
    --output) output_file="${2:?--output needs a file}"; shift 2 ;;
    --database) default_database="${2:?--database needs a name}"; shift 2 ;;
    --user) default_user="${2:?--user needs a name}"; shift 2 ;;
    --ports) ports="${2:?--ports needs a list}"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --email) email_to="${2:?--email needs an address}"; shift 2 ;;
    --no-email) no_email=1; shift ;;
    --no-attach) no_attach=1; shift ;;
    --password-file) password_file="${2:?--password-file needs a file}"; shift 2 ;;
    --password-prompt) password_prompt=1; shift ;;
    --statement-timeout) statement_timeout="${2:?--statement-timeout needs a value}"; shift 2 ;;
    --allow-write) allow_write=1; shift ;;
    --retry) retry_count="${2:?--retry needs a number}"; shift 2 ;;
    --group) group_filter="${group_filter:+$group_filter,}${2:?--group needs a name}"; shift 2 ;;
    --no-log) no_log=1; shift ;;
    --log-dir) log_dir="${2:?--log-dir needs a folder}"; shift 2 ;;
    --retry-delay) retry_delay="${2:?--retry-delay needs seconds}"; shift 2 ;;
    --test-email) test_email=1; shift ;;
    --version) echo "pg_fleet_query $VERSION"; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

send_email() {
  # $1 subject, $2 body, $3.. attachment files. Auto-pick transport:
  # sendmail with a MIME message when attaching (works everywhere),
  # otherwise mailx, else sendmail. Best effort only; never fails the run.
  [ "$no_email" -eq 1 ] && return 0
  [ -z "$email_to" ] && return 0
  local subject="$1" body="$2"; shift 2
  local attachments=()
  if [ "$no_attach" -eq 0 ] && [ "$attach_csv" = "true" ]; then
    local f
    for f in "$@"; do [ -f "$f" ] && attachments+=("$f"); done
  fi
  if [ "${#attachments[@]}" -gt 0 ] && command -v sendmail >/dev/null 2>&1 \
     && command -v base64 >/dev/null 2>&1; then
    local boundary
    boundary="pg_fleet_query_$$_$(date +%s)"
    {
      printf 'To: %s\nSubject: %s\nMIME-Version: 1.0\n' "$email_to" "$subject"
      printf 'Content-Type: multipart/mixed; boundary="%s"\n\n' "$boundary"
      printf -- '--%s\nContent-Type: text/plain; charset=utf-8\n\n%s\n' "$boundary" "$body"
      local f name
      for f in "${attachments[@]}"; do
        name="$(basename "$f")"
        printf -- '--%s\nContent-Type: text/csv; name="%s"\n' "$boundary" "$name"
        printf 'Content-Transfer-Encoding: base64\n'
        printf 'Content-Disposition: attachment; filename="%s"\n\n' "$name"
        base64 "$f"
      done
      printf -- '--%s--\n' "$boundary"
    } | sendmail -t 2>/dev/null \
      && echo "Summary email with ${#attachments[@]} attachment(s) sent to $email_to" \
      || echo "WARN: summary email failed (sendmail)" >&2
  elif command -v mailx >/dev/null 2>&1; then
    local mailx_args=(-s "$subject")
    if [ "${#attachments[@]}" -gt 0 ]; then
      local f
      for f in "${attachments[@]}"; do mailx_args+=(-a "$f"); done
    fi
    if printf '%s\n' "$body" | mailx "${mailx_args[@]}" "$email_to" 2>/dev/null; then
      echo "Summary email sent to $email_to"
    elif [ "${#attachments[@]}" -gt 0 ] \
         && printf '%s\n%s\n' "$body" "(CSV attachment failed; files are on $(hostname): ${attachments[*]})" \
            | mailx -s "$subject" "$email_to" 2>/dev/null; then
      echo "WARN: mailx could not attach CSVs; summary sent without attachments" >&2
    else
      echo "WARN: summary email failed (mailx)" >&2
    fi
  elif command -v sendmail >/dev/null 2>&1; then
    printf 'To: %s\nSubject: %s\n\n%s\n' "$email_to" "$subject" "$body" \
      | sendmail -t 2>/dev/null \
      && echo "Summary email sent to $email_to" \
      || echo "WARN: summary email failed (sendmail)" >&2
  else
    echo "WARN: email_to is set but neither mailx nor sendmail is installed" >&2
  fi
}

# --- password: prompt > password file > PGPASSWORD > ~/.pgpass ---
# Exported only into this script's environment for psql; never logged,
# never on a command line, never written anywhere.
setup_password() {
  if [ "$password_prompt" -eq 1 ]; then
    local pw=""
    if { exec 3< /dev/tty; } 2>/dev/null; then
      read -r -s -p "Password for $default_user: " pw <&3
      exec 3<&-
      echo >&2
    else
      read -r -s pw
    fi
    [ -n "$pw" ] || die "empty password entered"
    PGPASSWORD="$pw"; export PGPASSWORD
    echo "Password: from prompt"
  elif [ -n "$password_file" ]; then
    [ -f "$password_file" ] || die "password file not found: $password_file"
    local perms
    perms="$(stat -c '%a' "$password_file" 2>/dev/null || stat -f '%Lp' "$password_file" 2>/dev/null || echo '')"
    case "$perms" in
      600|400|'') ;;
      *) echo "WARN: $password_file permissions are $perms; chmod 600 it" >&2 ;;
    esac
    PGPASSWORD="$(head -n 1 "$password_file" | tr -d '\r\n')"
    [ -n "$PGPASSWORD" ] || die "password file is empty: $password_file"
    export PGPASSWORD
    echo "Password: from file $password_file"
  elif [ -n "${PGPASSWORD:-}" ]; then
    echo "Password: from PGPASSWORD environment"
  else
    echo "Password: from ~/.pgpass (psql default)"
  fi
}

if [ "$test_email" -eq 1 ]; then
  [ -n "$email_to" ] || die "--test-email needs --email ADDR or email_to in pg_fleet_query.conf"
  send_email "pg_fleet_query test email" \
    "Test summary from pg_fleet_query $VERSION on $(hostname). No servers were contacted."
  exit 0
fi

command -v psql >/dev/null 2>&1 || die "psql not found in PATH"

# --- auto-pick input files ---
pick() { # $1 explicit, $2 filename
  if [ -n "$1" ]; then echo "$1"; return; fi
  if [ -f "$SCRIPT_DIR/$2" ]; then echo "$SCRIPT_DIR/$2"; return; fi
  if [ -f "./$2" ]; then echo "./$2"; return; fi
  echo ""
}
servers_file="$(pick "$servers_file" servers.txt)"
if [ -z "$servers_file" ] || [ ! -f "$servers_file" ]; then
  die "servers.txt not found (looked next to the script and in the current folder; or use --servers FILE)"
fi

if [ -z "$query" ]; then
  sql_file="$(pick "$sql_file" query.sql)"
  if [ -z "$sql_file" ] || [ ! -f "$sql_file" ]; then
    die "no query given and query.sql not found (use --query SQL or --sql-file FILE)"
  fi
  query="$(cat "$sql_file")"
fi
# Trim trailing whitespace and one trailing semicolon for the COPY wrapper.
query="$(printf '%s' "$query" | sed 's/[[:space:]]*$//;s/;$//')"
[ -n "$query" ] || die "query is empty"
# --- read-only guard (feature 3) ---
# Strip comments and string literals, then look for write/DDL keywords.
# This also catches data-modifying CTEs (WITH x AS (DELETE ...) SELECT).
# Server-side backstop: default_transaction_read_only=on via PGOPTIONS.
query_code="$(printf '%s' "$query" | sed "s/'[^']*'//g" | grep -v '^[[:space:]]*--' | tr '[:lower:]' '[:upper:]')"
first_word="$(printf '%s' "$query_code" | sed 's/^[[:space:]]*//' | awk '{print $1}')"
if [ "$allow_write" -eq 0 ]; then
  case "$first_word" in
    SELECT|WITH|TABLE|VALUES|EXPLAIN) ;;
    *) die "read-only guard: query starts with '${first_word:-?}', not SELECT/WITH. Use --allow-write only if you really mean to change data." ;;
  esac
  if printf '%s' "$query_code" | grep -Eq '\b(INSERT|UPDATE|DELETE|MERGE|CREATE|ALTER|DROP|TRUNCATE|GRANT|REVOKE|COPY|CALL|DO|VACUUM|REINDEX|CLUSTER|REFRESH|ANALYZE)\b'; then
    die "read-only guard: query contains a write/DDL keyword. Use --allow-write only if you really mean to change data."
  fi
else
  echo "WARN: --allow-write given; read-only guard is OFF for this run" >&2
fi
# --- statement timeout (feature 2) ---
case "$statement_timeout" in
  0) ;;
  *[!0-9a-z]*) die "statement_timeout must look like 30s, 2min, 500ms or 0 (got: $statement_timeout)" ;;
esac
case "$retry_count" in *[!0-9]*|'') die "retry_count must be a number (got: $retry_count)" ;; esac

# --- parse servers.txt ---
# Each entry: host|port-or-empty|database|user|groups (comma-separated)
entries=()
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  line="$(echo "$line" | tr ',' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  # shellcheck disable=SC2206
  fields=($line)
  host="${fields[0]}"
  port=""; database="$default_database"; user="$default_user"; groups=""
  if [[ "$host" == *:* ]]; then
    port="${host##*:}"; host="${host%%:*}"
    fields=("${fields[@]:1}")
  else
    fields=("${fields[@]:1}")
  fi
  for field in "${fields[@]:-}"; do
    [ -z "$field" ] && continue
    if [[ "$field" == group=* ]]; then
      groups="$(echo "${field#group=}" | tr '+' ',')"
    elif [[ "$field" =~ ^[0-9]+$ ]] && [ -z "$port" ]; then
      port="$field"
    elif [ "$database" = "$default_database" ] && [ "$field" != "$default_database" ]; then
      database="$field"
    else
      user="$field"
    fi
  done
  entries+=("$host|$port|$database|$user|$groups")
done < "$servers_file"
[ "${#entries[@]}" -gt 0 ] || die "no servers found in $servers_file"
# --- group filter (feature 5) ---
if [ -n "$group_filter" ]; then
  filtered=()
  for entry in "${entries[@]}"; do
    IFS='|' read -r _h _p _d _u groups <<< "$entry"
    for want in $(echo "$group_filter" | tr ',' ' '); do
      case ",$groups," in *",$want,"*) filtered+=("$entry"); break ;; esac
    done
  done
  entries=("${filtered[@]:-}")
  # Drop the empty placeholder bash inserts for an empty array under set -u.
  [ "${#entries[@]}" -eq 1 ] && [ -z "${entries[0]}" ] && entries=()
  [ "${#entries[@]}" -gt 0 ] || die "no servers tagged group=$group_filter in $servers_file"
  echo "Group filter: $group_filter (${#entries[@]} server(s) selected)"
fi

if [ -z "$output_file" ]; then
  output_file="$output_dir/results_$(date +%Y%m%d_%H%M%S).csv"
fi
errors_file="${output_file%.csv}.errors.csv"

run_stamp="$(date +%Y%m%d_%H%M%S)"
log_file=""
if [ "$no_log" -eq 0 ] && [ "$execution_log" = "true" ]; then
  mkdir -p "$log_dir"
  log_file="$log_dir/pg_fleet_query_${run_stamp}.log"
  # Everything from here (stdout + stderr) also goes to the execution log,
  # kept for future reference and attached to the summary email.
  exec > >(tee -a "$log_file") 2>&1
  # Retention: delete our own logs older than log_retention_days.
  case "$log_retention_days" in
    *[!0-9]*|'') ;;
    *) find "$log_dir" -maxdepth 1 -name 'pg_fleet_query_*.log' \
         -mtime +"$log_retention_days" -delete 2>/dev/null || true ;;
  esac
fi

echo "=================================================================="
echo "pg_fleet_query $VERSION  started $(date '+%Y-%m-%d %H:%M:%S %Z')  by $(whoami)@$(hostname)"
echo "Servers file : $servers_file (${#entries[@]} server(s)${group_filter:+, group=$group_filter})"
echo "Ports to try : $ports"
echo "Statement timeout: $statement_timeout   Retries per server: $retry_count"
echo "Read-only guard: $([ "$allow_write" -eq 1 ] && echo 'OFF (--allow-write)' || echo 'ON')"
echo "Output       : $output_file"
echo "Errors       : $errors_file"
[ -n "$log_file" ] && echo "Execution log: $log_file"
echo "Query:"
printf '%s\n' "$query" | sed 's/^/  /'
echo "------------------------------------------------------------------"

if [ "$dry_run" -eq 1 ]; then
  for entry in "${entries[@]}"; do
    IFS='|' read -r host port database user groups <<< "$entry"
    echo "DRY-RUN $host port=${port:-auto($ports)} db=$database user=$user groups=${groups:-none}"
  done
  echo "Dry run only: nothing was connected."
  exit 0
fi

setup_password
mkdir -p "$(dirname "$output_file")"
: > "$output_file"
printf 'server,ports_tried,database,error\n' > "$errors_file"

export PGCONNECT_TIMEOUT="$connect_timeout"
export PGSSLMODE="$sslmode"
# Server-side guards for every psql session in this run.
pgoptions=""
[ "$statement_timeout" != "0" ] && pgoptions="-c statement_timeout=$statement_timeout"
[ "$allow_write" -eq 0 ] && pgoptions="$pgoptions -c default_transaction_read_only=on"
[ -n "$pgoptions" ] && export PGOPTIONS="$pgoptions"

sql_literal() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"; }
csv_field() { printf '"%s"' "$(printf '%s' "$1" | sed 's/"/""/g' | tr '\n' ' ')"; }

ok=0; failed=0; header_done=0
for entry in "${entries[@]}"; do
  IFS='|' read -r host port database user groups <<< "$entry"
  if [ -n "$port" ]; then try_ports="$port"; else try_ports="$ports"; fi
  server_start="$(date +%s)"
  attempt=0; done_ok=0; last_error=""; connected_port=""
  # --- retry loop (feature 4): whole attempt = port probe + query ---
  while [ "$attempt" -le "$retry_count" ]; do
    attempt=$((attempt + 1))
    connected_port=""
    for try_port in $try_ports; do
      if err="$(psql -h "$host" -p "$try_port" -U "$user" -d "$database" \
                  -v ON_ERROR_STOP=1 -Atqc 'SELECT 1' 2>&1 >/dev/null)"; then
        connected_port="$try_port"; break
      else
        last_error="$err"
      fi
    done
    if [ -n "$connected_port" ]; then
      lines_before="$(wc -l < "$output_file")"
      wrapped="COPY (SELECT $(sql_literal "$host") AS server, $connected_port AS port, $(sql_literal "$database") AS database, 'OK' AS status, q.* FROM ($query) q) TO STDOUT WITH (FORMAT csv, HEADER $([ "$header_done" -eq 0 ] && echo true || echo false))"
      if psql -h "$host" -p "$connected_port" -U "$user" -d "$database" \
           -v ON_ERROR_STOP=1 -Atqc "$wrapped" >> "$output_file" 2>/tmp/pg_fleet_query_err.$$; then
        done_ok=1; header_done=1
        rows=$(( $(wc -l < "$output_file") - lines_before ))
        [ "$attempt" -eq 1 ] && [ "$lines_before" -eq 0 ] && rows=$((rows - 1))
        break
      else
        last_error="$(cat /tmp/pg_fleet_query_err.$$)"
        # Remove any partial rows this attempt appended.
        head -n "$lines_before" "$output_file" > /tmp/pg_fleet_query_trim.$$
        mv /tmp/pg_fleet_query_trim.$$ "$output_file"
        [ "$lines_before" -eq 0 ] && header_done=0
      fi
      rm -f /tmp/pg_fleet_query_err.$$
    fi
    if [ "$attempt" -le "$retry_count" ]; then
      echo "RETRY  $host attempt $attempt failed, retrying in ${retry_delay}s..."
      sleep "$retry_delay"
    fi
  done
  duration=$(( $(date +%s) - server_start ))
  if [ "$done_ok" -eq 1 ]; then
    ok=$((ok + 1))
    echo "OK     $host:$connected_port db=$database rows=$rows duration=${duration}s attempts=$attempt"
  else
    failed=$((failed + 1))
    echo "FAILED $host (tried: $try_ports, attempts=$attempt) db=$database duration=${duration}s"
    echo "       error: $(printf '%s' "$last_error" | head -n 1)"
    printf '%s,%s,%s,%s\n' "$(csv_field "$host")" "$(csv_field "$try_ports")" \
      "$(csv_field "$database")" "$(csv_field "$last_error")" >> "$errors_file"
  fi
done

summary="pg_fleet_query $VERSION finished $(date '+%Y-%m-%d %H:%M:%S %Z'): $ok OK, $failed failed, ${#entries[@]} total.
Results: $output_file
Errors:  $errors_file${log_file:+
Log:     $log_file}"
echo "------------------------------------------------------------------"
echo "$summary"
send_email "pg_fleet_query: $ok OK, $failed failed" "$summary" \
  "$output_file" "$errors_file" ${log_file:+"$log_file"}
# Flush the tee'd execution log before exiting.
exec >&- 2>&-
wait 2>/dev/null || true
[ "$failed" -eq 0 ]
