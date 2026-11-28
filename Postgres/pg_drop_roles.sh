#!/usr/bin/env bash
#
# pg_delete_users.sh
#
# Scan multiple PostgreSQL servers for availability and role existence,
# display a pre-deletion report, request explicit operator approval,
# and delete the specified users/roles safely.
#

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults & Globals
# ---------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"
DEFAULT_PORT="5432"
DEFAULT_DB="postgres"
DEFAULT_ADMIN_USER="${PGUSER:-postgres}"
CONNECT_TIMEOUT="5"

SERVERS_ARG=""
SERVERS_FILE=""
USERS_ARG=""
USERS_FILE=""
PG_PORT="$DEFAULT_PORT"
PG_DB="$DEFAULT_DB"
PG_ADMIN_USER="$DEFAULT_ADMIN_USER"
DRY_RUN=false
TERMINATE_SESSIONS=false
REASSIGN_TO=""
LOG_FILE=""

# Colors (disabled automatically if not a TTY)
if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    BOLD='\033[1m'
    NC='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    BOLD=''
    NC=''
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS]

Scan multiple PostgreSQL servers, verify server availability and user existence,
prompt for approval, and delete the specified PostgreSQL roles/users.

Server Selection (at least one required):
  -s, --servers LIST         Comma-separated list of servers (host, host:port, or postgres:// URI)
  -S, --servers-file FILE    File containing one server per line (# comments and blank lines ignored)

User Selection (at least one required):
  -u, --users LIST           Comma-separated list of Postgres usernames/roles to delete
  -U, --users-file FILE      File containing one username per line (# comments and blank lines ignored)

Connection Options:
  -a, --admin-user USER      Admin role used to connect (default: \$PGUSER or 'postgres')
  -d, --database DB          Database to connect to (default: '$DEFAULT_DB')
  -p, --port PORT            Default port when not specified in server entry (default: '$DEFAULT_PORT')
  -t, --timeout SECONDS      Connection timeout in seconds (default: $CONNECT_TIMEOUT)

Safety & Execution Options:
      --dry-run              Scan servers and show deletion plan without making any changes
      --terminate-sessions   Terminate active sessions for target users before dropping them
      --reassign-to ROLE     Reassign owned objects to ROLE and drop remaining privileges before dropping
  -l, --log FILE             Append scan and deletion audit results to FILE
  -h, --help                 Show this help message and exit

Authentication:
  Uses standard libpq authentication (~/.pgpass, PGPASSWORD, Kerberos/IAM, or peer).

Examples:
  $SCRIPT_NAME -s db1.internal,db2.internal:5433 -u alice,bob
  $SCRIPT_NAME -S servers.txt -U users_to_remove.txt --reassign-to db_archive --dry-run
EOF
}

log_msg() {
    local msg="$1"
    if [[ -n "$LOG_FILE" ]]; then
        printf '[%s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$msg" >> "$LOG_FILE"
    fi
}

die() {
    printf "${RED}Error:${NC} %s\n" "$1" >&2
    exit 1
}

trim() {
    local var="$1"
    var="${var#"${var%%[![:space:]]*}"}"
    var="${var%"${var##*[![:space:]]}"}"
    printf '%s' "$var"
}

# Build psql connection arguments for a given server entry
# Outputs null-separated or newline-separated args? Uses a global array PSQL_CONN_ARGS.
build_psql_conn_args() {
    local server="$1"
    PSQL_CONN_ARGS=(-X -w --no-psqlrc)

    if [[ "$server" == postgres://* || "$server" == postgresql://* ]]; then
        PSQL_CONN_ARGS+=("$server")
    else
        local host="$server"
        local port="$PG_PORT"
        if [[ "$server" == *:* ]]; then
            host="${server%%:*}"
            port="${server##*:}"
        fi
        PSQL_CONN_ARGS+=(-h "$host" -p "$port" -U "$PG_ADMIN_USER" -d "$PG_DB")
    fi
}

run_psql_query() {
    local server="$1"
    local sql="$2"
    shift 2
    build_psql_conn_args "$server"
    PGCONNECT_TIMEOUT="$CONNECT_TIMEOUT" psql "${PSQL_CONN_ARGS[@]}" "$@" -t -A -c "$sql"
}

# ---------------------------------------------------------------------------
# Argument Parsing
# ---------------------------------------------------------------------------
if [[ $# -eq 0 ]]; then
    usage
    exit 1
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        -s|--servers)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            SERVERS_ARG="$2"
            shift 2
            ;;
        -S|--servers-file)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            SERVERS_FILE="$2"
            shift 2
            ;;
        -u|--users)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            USERS_ARG="$2"
            shift 2
            ;;
        -U|--users-file)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            USERS_FILE="$2"
            shift 2
            ;;
        -a|--admin-user)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            PG_ADMIN_USER="$2"
            shift 2
            ;;
        -d|--database)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            PG_DB="$2"
            shift 2
            ;;
        -p|--port)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            PG_PORT="$2"
            shift 2
            ;;
        -t|--timeout)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            CONNECT_TIMEOUT="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --terminate-sessions)
            TERMINATE_SESSIONS=true
            shift
            ;;
        --reassign-to)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            REASSIGN_TO="$2"
            shift 2
            ;;
        -l|--log)
            [[ $# -lt 2 ]] && die "Missing value for $1"
            LOG_FILE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1 (use --help for usage)"
            ;;
    esac
done

# ---------------------------------------------------------------------------
# Pre-flight Checks & Input Loading
# ---------------------------------------------------------------------------
command -v psql >/dev/null 2>&1 || die "'psql' client not found in PATH. Please install PostgreSQL client tools."

declare -a SERVERS=()
declare -a USERS=()

if [[ -n "$SERVERS_ARG" ]]; then
    IFS=',' read -r -a _raw_servers <<< "$SERVERS_ARG"
    for item in "${_raw_servers[@]}"; do
        item="$(trim "$item")"
        [[ -n "$item" ]] && SERVERS+=("$item")
    done
fi

if [[ -n "$SERVERS_FILE" ]]; then
    [[ -f "$SERVERS_FILE" ]] || die "Servers file not found: $SERVERS_FILE"
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(trim "$line")"
        [[ -n "$line" ]] && SERVERS+=("$line")
    done < "$SERVERS_FILE"
fi

if [[ -n "$USERS_ARG" ]]; then
    IFS=',' read -r -a _raw_users <<< "$USERS_ARG"
    for item in "${_raw_users[@]}"; do
        item="$(trim "$item")"
        [[ -n "$item" ]] && USERS+=("$item")
    done
fi

if [[ -n "$USERS_FILE" ]]; then
    [[ -f "$USERS_FILE" ]] || die "Users file not found: $USERS_FILE"
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(trim "$line")"
        [[ -n "$line" ]] && USERS+=("$line")
    done < "$USERS_FILE"
fi

[[ ${#SERVERS[@]} -gt 0 ]] || die "No servers specified. Use -s/--servers or -S/--servers-file."
[[ ${#USERS[@]} -gt 0 ]] || die "No users specified. Use -u/--users or -U/--users-file."

# Deduplicate servers and users while preserving order
dedupe_array() {
    local -n _arr=$1
    local -A _seen=()
    local -a _out=()
    for elem in "${_arr[@]}"; do
        if [[ -z "${_seen[$elem]+x}" ]]; then
            _seen["$elem"]=1
            _out+=("$elem")
        fi
    done
    _arr=("${_out[@]}")
}

dedupe_array SERVERS
dedupe_array USERS

if [[ -n "$LOG_FILE" ]]; then
    touch "$LOG_FILE" || die "Cannot write to log file: $LOG_FILE"
    log_msg "=== Starting pg_delete_users run (dry_run=$DRY_RUN, admin=$PG_ADMIN_USER) ==="
fi

# ---------------------------------------------------------------------------
# Phase 1: Scan Servers & Check Availability
# ---------------------------------------------------------------------------
printf "\n${BOLD}=== Phase 1: Scanning Servers & Checking Availability ===${NC}\n"
printf "Servers to scan : %d\n" "${#SERVERS[@]}"
printf "Target users    : %s\n\n" "${USERS[*]}"

declare -A SERVER_STATUS=()      # server -> ONLINE | UNREACHABLE
declare -A SERVER_VERSION=()     # server -> version string
declare -A USER_EXISTS=()        # "server|user" -> 1 | 0
declare -A USER_IS_SUPER=()      # "server|user" -> t | f
declare -A USER_SESSIONS=()      # "server|user" -> active session count
declare -A USER_BLOCKED=()       # "server|user" -> reason if protected

# Queue of approved candidates: "server|user"
declare -a DELETION_CANDIDATES=()

is_protected_role() {
    local role="$1"
    case "$role" in
        postgres|rdsadmin|cloudsqladmin|azure_pg_admin|pg_*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

for server in "${SERVERS[@]}"; do
    printf "Checking %-35s ... " "$server"
    if version_out="$(run_psql_query "$server" "SELECT split_part(version(), ' ', 1) || ' ' || split_part(version(), ' ', 2);" 2>/dev/null)"; then
        SERVER_STATUS["$server"]="ONLINE"
        SERVER_VERSION["$server"]="$version_out"
        printf "${GREEN}ONLINE${NC} (%s)\n" "$version_out"
        log_msg "SCAN server=$server status=ONLINE version=\"$version_out\""

        # Check each target user on this server
        for user in "${USERS[@]}"; do
            key="${server}|${user}"

            if is_protected_role "$user"; then
                USER_BLOCKED["$key"]="protected system role"
            fi

            role_info="$(run_psql_query "$server" \
                "SELECT r.rolsuper, (SELECT count(*) FROM pg_stat_activity a WHERE a.usename = r.rolname) FROM pg_roles r WHERE r.rolname = :'target_user';" \
                -v target_user="$user" 2>/dev/null || true)"

            if [[ -n "$role_info" ]]; then
                USER_EXISTS["$key"]="1"
                IFS='|' read -r is_super sess_count <<< "$role_info"
                USER_IS_SUPER["$key"]="$is_super"
                USER_SESSIONS["$key"]="$sess_count"

                if [[ -z "${USER_BLOCKED[$key]+x}" ]]; then
                    DELETION_CANDIDATES+=("$key")
                fi
                log_msg "SCAN server=$server user=$user exists=true superuser=$is_super active_sessions=$sess_count"
            else
                USER_EXISTS["$key"]="0"
                USER_IS_SUPER["$key"]="f"
                USER_SESSIONS["$key"]="0"
                log_msg "SCAN server=$server user=$user exists=false"
            fi
        done
    else
        SERVER_STATUS["$server"]="UNREACHABLE"
        printf "${RED}UNREACHABLE${NC}\n"
        log_msg "SCAN server=$server status=UNREACHABLE"
    fi
done

# ---------------------------------------------------------------------------
# Phase 2: Availability Report & Approval Gate
# ---------------------------------------------------------------------------
printf "\n${BOLD}=== Phase 2: Availability & Pre-Deletion Report ===${NC}\n"
printf "%-30s %-18s %-14s %-10s %-10s %s\n" "SERVER" "USER" "STATUS" "SUPERUSER" "SESSIONS" "NOTES"
printf "%-30s %-18s %-14s %-10s %-10s %s\n" "------------------------------" "------------------" "--------------" "----------" "----------" "--------------------"

for server in "${SERVERS[@]}"; do
    if [[ "${SERVER_STATUS[$server]}" != "ONLINE" ]]; then
        printf "%-30s %-18s ${RED}%-14s${NC} %-10s %-10s %s\n" "$server" "(all)" "UNREACHABLE" "-" "-" "Skipped (cannot connect)"
        continue
    fi

    for user in "${USERS[@]}"; do
        key="${server}|${user}"
        if [[ "${USER_EXISTS[$key]}" == "1" ]]; then
            super="${USER_IS_SUPER[$key]}"
            sess="${USER_SESSIONS[$key]}"
            note=""
            if [[ -n "${USER_BLOCKED[$key]+x}" ]]; then
                note="${RED}BLOCKED: ${USER_BLOCKED[$key]}${NC}"
                status_str="${YELLOW}PROTECTED${NC}"
            else
                status_str="${GREEN}EXISTS${NC}"
                if [[ "$super" == "t" ]]; then
                    note="${YELLOW}Warning: superuser${NC}"
                fi
                if [[ "$sess" -gt 0 ]]; then
                    if [[ "$TERMINATE_SESSIONS" == true ]]; then
                        note="${note:+$note; }${YELLOW}will terminate $sess session(s)${NC}"
                    else
                        note="${note:+$note; }${YELLOW}$sess active session(s)${NC}"
                    fi
                fi
            fi
            printf "%-30s %-18s %-23b %-10s %-10s %b\n" "$server" "$user" "$status_str" "$super" "$sess" "$note"
        else
            printf "%-30s %-18s %-14s %-10s %-10s %s\n" "$server" "$user" "NOT FOUND" "-" "-" "No action needed"
        fi
    done
done

printf "\nSummary: ${BOLD}%d${NC} user/server deletion(s) queued.\n" "${#DELETION_CANDIDATES[@]}"
if [[ -n "$REASSIGN_TO" ]]; then
    printf "Object handling: Owned objects will be reassigned to '${BOLD}%s${NC}' and remaining privileges dropped.\n" "$REASSIGN_TO"
fi
if [[ "$TERMINATE_SESSIONS" == true ]]; then
    printf "Session handling: Active sessions for target users will be terminated prior to drop.\n"
fi

if [[ ${#DELETION_CANDIDATES[@]} -eq 0 ]]; then
    printf "\n${YELLOW}Nothing to delete on reachable servers. Exiting.${NC}\n"
    log_msg "No eligible users found for deletion. Exiting."
    exit 0
fi

if [[ "$DRY_RUN" == true ]]; then
    printf "\n${BLUE}[DRY-RUN]${NC} No changes were made.\n"
    log_msg "Dry-run complete. No changes made."
    exit 0
fi

# Interactive Approval
printf "\n${YELLOW}WARNING: Role deletion is permanent.${NC}\n"
read -r -p "Type 'DELETE' to approve and execute the deletions above (anything else aborts): " approval
if [[ "$approval" != "DELETE" ]]; then
    printf "${RED}Aborted by operator. No users were deleted.${NC}\n"
    log_msg "ABORTED by operator (input='$approval')."
    exit 1
fi

# ---------------------------------------------------------------------------
# Phase 3: Execute Approved Deletions
# ---------------------------------------------------------------------------
printf "\n${BOLD}=== Phase 3: Executing Deletions ===${NC}\n"
success_count=0
fail_count=0

for key in "${DELETION_CANDIDATES[@]}"; do
    server="${key%%|*}"
    user="${key##*|}"
    printf "Deleting %-18s on %-30s ... " "'$user'" "$server"

    build_psql_conn_args "$server"

    # Build a safe SQL script using format('%I', :'target_user') + \gexec to prevent SQL injection
    sql_commands=""
    if [[ "$TERMINATE_SESSIONS" == true ]]; then
        sql_commands+="SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = :'target_user' AND pid <> pg_backend_pid();"
        sql_commands+=$'\n'
    fi

    if [[ -n "$REASSIGN_TO" ]]; then
        sql_commands+="SELECT format('REASSIGN OWNED BY %I TO %I;', :'target_user', :'reassign_role') \\gexec"
        sql_commands+=$'\n'
        sql_commands+="SELECT format('DROP OWNED BY %I;', :'target_user') \\gexec"
        sql_commands+=$'\n'
    fi

    sql_commands+="SELECT format('DROP ROLE IF EXISTS %I;', :'target_user') \\gexec"

    psql_vars=(-v ON_ERROR_STOP=1 -v target_user="$user")
    if [[ -n "$REASSIGN_TO" ]]; then
        psql_vars+=(-v reassign_role="$REASSIGN_TO")
    fi

    if err_out="$(printf '%s\n' "$sql_commands" | PGCONNECT_TIMEOUT="$CONNECT_TIMEOUT" psql "${PSQL_CONN_ARGS[@]}" "${psql_vars[@]}" 2>&1 >/dev/null)"; then
        printf "${GREEN}DELETED${NC}\n"
        log_msg "DELETE server=$server user=$user result=SUCCESS"
        ((success_count++)) || true
    else
        printf "${RED}FAILED${NC}\n"
        printf "  ${RED}Reason:${NC} %s\n" "${err_out//$'\n'/ }" >&2
        log_msg "DELETE server=$server user=$user result=FAILED error=\"${err_out//$'\n'/ }\""
        ((fail_count++)) || true
    fi
done

printf "\n${BOLD}=== Final Summary ===${NC}\n"
printf "Succeeded : ${GREEN}%d${NC}\n" "$success_count"
printf "Failed    : ${RED}%d${NC}\n" "$fail_count"
log_msg "=== Completed run: succeeded=$success_count failed=$fail_count ==="

if [[ $fail_count -gt 0 ]]; then
    exit 1
fi
exit 0