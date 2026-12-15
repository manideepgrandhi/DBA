#!/usr/bin/env bash
# Author: Manideep Grandhi
#
# aurora_pg_endpoints_report.sh - Aurora PostgreSQL clusters across AWS accounts (profiles) and regions,
# with writer / reader endpoints and instance counts, plus the remote member clusters of every
# Aurora global database. READ-ONLY: sts / iam / ec2 describe / rds describe calls only.
#
# Output: one CSV, one row per cluster. Clusters of the same global database are listed together
# (primary first, then secondaries by region); standalone clusters follow.
# Settings: ONE file, aurora_pg_endpoints_report.conf next to the script (required, no built-in values).
# Exit:   0 report written, 1 usage / bad settings, 2 pre-check failed (missing tool or no usable profile),
#         3 report written but some AWS calls failed, 4 output error.

set -Eeuo pipefail
umask 077

readonly SCRIPT_NAME="${0##*/}"
readonly SCRIPT_VERSION="1.0.0"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly SCRIPT_DIR
readonly CONFIG_NAME="aurora_pg_endpoints_report.conf"
readonly ENGINE="aurora-postgresql"

if (( BASH_VERSINFO[0] < 4 )); then
    echo "$SCRIPT_NAME: bash 4+ required (found $BASH_VERSION)" >&2; exit 2
fi

# ---------------------------------------------------------------------------- logging
log_info()  { printf '%s [INFO] %s\n'  "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
log_warn()  { printf '%s [WARN] %s\n'  "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
log_error() { printf '%s [ERROR] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
die() { local c="$1"; shift; log_error "$*"; exit "$c"; }

usage() {
    cat <<USAGE
$SCRIPT_NAME v$SCRIPT_VERSION - Aurora PostgreSQL endpoints and global database members (read-only), CSV output

Usage: $SCRIPT_NAME [options]

Settings come from ONE file, $CONFIG_NAME next to the script (required). Every option below can also
be a line in it (long name without --). CLI options override the file for one run.

  -P, --profile NAME        AWS CLI profile / account; repeatable or comma-separated; empty = current login
  -r, --region REGION       Region(s); repeatable or comma-separated. Replaces all-regions for this run
  -A, --all-regions         Every enabled region (ec2 describe-regions)
  -i, --identifier GLOB     Cluster identifier filter (glob); comma-separated or repeatable
  -o, --output-dir DIR      Write the CSV into DIR; empty = print the CSV to the screen
      --prefix NAME         Start of the report file name
  -l, --log-file FILE       Append log lines to FILE; empty = no log file
      --config FILE         Use FILE instead of $CONFIG_NAME next to the script
      --check-config        Validate the settings, print them, no AWS calls
  -h, --help / -V, --version

AWS calls (all read-only): sts get-caller-identity; iam list-account-aliases (optional, account names);
ec2 describe-regions (all-regions=yes); rds describe-db-clusters, describe-db-instances,
describe-global-clusters (once per account).
USAGE
}

# ---------------------------------------------------------------------------- helpers
trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }
add_list() { local -n _a="$1"; local _i; local -a _p; IFS=',' read -r -a _p <<<"$2"
             for _i in "${_p[@]}"; do _i="$(trim "$_i")"; [[ -n "$_i" ]] && _a+=("$_i"); done; return 0; }
key_name() { local k="${1//_/-}"; printf '%s' "${k,,}"; }
need_arg() { [[ "$2" -ge 2 ]] || die 1 "Option $1 requires a value (see --help)"; }
abspath() { local p="$1"; if [[ "$p" == /* || "$p" =~ ^[A-Za-z]:[\\/] ]]; then printf '%s' "$p"; else printf '%s/%s' "$(pwd -P)" "$p"; fi; }

# ---------------------------------------------------------------------------- settings
CONFIG_FILE=""; CHECK_CONFIG=0
declare -A CFG=() SEEN=() ACCOUNT_NAMES=()
REQUIRED_KEYS=(profile all-regions region identifier output-dir prefix log-file parallel aws-timeout max-attempts)

set_cfg() {   # set_cfg KEY VALUE: store one known setting; return 1 for an unknown key
    local k; k="$(key_name "$1")"
    case "$k" in
        profile|all-regions|region|identifier|output-dir|prefix|log-file|parallel|aws-timeout|max-attempts)
            CFG[$k]="$2" ;;
        *) return 1 ;;
    esac
    SEEN[$k]=1
}

load_config() {
    local file="$1" line key val lineno=0
    [[ -r "$file" ]] || die 1 "Settings file not found: $file (keep it next to the script or use --config FILE)"
    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$(( lineno + 1 ))
        line="${line%$'\r'}"
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *=* ]] || die 1 "Config $file:$lineno: expected key=value (got: $line)"
        key="$(trim "${line%%=*}")"; val="$(trim "${line#*=}")"
        if [[ "$key" =~ ^[0-9]{12}$ ]]; then
            [[ -n "$val" ]] || die 1 "Config $file:$lineno: account $key has no name"
            ACCOUNT_NAMES[$key]="$val"; continue
        fi
        if [[ "${key,,}" =~ ^(aws_)?(access_key|secret|session_token) ]]; then
            die 1 "Config $file:$lineno: credentials are not accepted here; use an AWS CLI profile / SSO / role"
        fi
        set_cfg "$key" "$val" || die 1 "Config $file:$lineno: unknown setting '$key'"
    done <"$file"
    local k
    for k in "${REQUIRED_KEYS[@]}"; do
        [[ -n "${SEEN[$k]:-}" ]] || die 1 "Config $file: setting '$k' is missing"
    done
}

# ---------------------------------------------------------------------------- CLI
declare -a CLI_PROFILES=() CLI_REGIONS=() CLI_IDS=()
CLI_ALL=""; CLI_OUT=""; CLI_OUT_SET=0; CLI_PREFIX=""; CLI_LOG=""; CLI_LOG_SET=0
while (( $# )); do
    case "$1" in
        -P|--profile)     need_arg "$1" $#; add_list CLI_PROFILES "$2"; shift 2 ;;
        -r|--region)      need_arg "$1" $#; add_list CLI_REGIONS "$2"; CLI_ALL=no; shift 2 ;;
        -A|--all-regions) CLI_ALL=yes; shift ;;
        -i|--identifier)  need_arg "$1" $#; add_list CLI_IDS "$2"; shift 2 ;;
        -o|--output-dir)  need_arg "$1" $#; CLI_OUT="$2"; CLI_OUT_SET=1; shift 2 ;;
        --prefix)         need_arg "$1" $#; CLI_PREFIX="$2"; shift 2 ;;
        -l|--log-file)    need_arg "$1" $#; CLI_LOG="$2"; CLI_LOG_SET=1; shift 2 ;;
        --config)         need_arg "$1" $#; CONFIG_FILE="$2"; shift 2 ;;
        --check-config)   CHECK_CONFIG=1; shift ;;
        -h|--help)        usage; exit 0 ;;
        -V|--version)     echo "$SCRIPT_NAME $SCRIPT_VERSION"; exit 0 ;;
        *) die 1 "Unknown option: $1 (see --help)" ;;
    esac
done

[[ -n "$CONFIG_FILE" ]] || CONFIG_FILE="$SCRIPT_DIR/$CONFIG_NAME"
load_config "$CONFIG_FILE"

declare -a PROFILES=() REGIONS=() IDENTIFIERS=()
add_list PROFILES "${CFG[profile]}"
ALL_REGIONS="${CFG[all-regions],,}"
case "$ALL_REGIONS" in yes|true|1|on) ALL_REGIONS=yes ;; no|false|0|off) ALL_REGIONS=no ;;
    *) die 1 "Config $CONFIG_FILE: all-regions must be yes or no (got '${CFG[all-regions]}')" ;; esac
add_list REGIONS "${CFG[region]}"
add_list IDENTIFIERS "${CFG[identifier]}"
OUTPUT_DIR="${CFG[output-dir]}"; PREFIX="${CFG[prefix]}"; LOG_FILE="${CFG[log-file]}"
PARALLEL="${CFG[parallel]}"; AWS_TIMEOUT="${CFG[aws-timeout]}"; MAX_ATTEMPTS="${CFG[max-attempts]}"

(( ${#CLI_PROFILES[@]} )) && PROFILES=("${CLI_PROFILES[@]}")
[[ -n "$CLI_ALL" ]] && ALL_REGIONS="$CLI_ALL"
(( ${#CLI_REGIONS[@]} )) && REGIONS=("${CLI_REGIONS[@]}") && ALL_REGIONS=no
if (( ${#CLI_IDS[@]} )); then IDENTIFIERS=("${CLI_IDS[@]}"); fi
(( CLI_OUT_SET )) && OUTPUT_DIR="$CLI_OUT"
[[ -n "$CLI_PREFIX" ]] && PREFIX="$CLI_PREFIX"
(( CLI_LOG_SET )) && LOG_FILE="$CLI_LOG"

[[ "$PARALLEL" =~ ^[0-9]+$ ]] && (( PARALLEL >= 1 && PARALLEL <= 32 )) || die 1 "parallel must be 1-32 (got '$PARALLEL')"
[[ "$AWS_TIMEOUT" =~ ^[0-9]+$ ]] && (( AWS_TIMEOUT >= 1 )) || die 1 "aws-timeout must be a number of seconds (got '$AWS_TIMEOUT')"
[[ "$MAX_ATTEMPTS" =~ ^[0-9]+$ ]] && (( MAX_ATTEMPTS >= 1 )) || die 1 "max-attempts must be a number (got '$MAX_ATTEMPTS')"
[[ -n "$PREFIX" ]] || die 1 "prefix must not be empty"
[[ "$PREFIX" =~ ^[A-Za-z0-9._-]+$ ]] || die 1 "prefix may only contain letters, digits, . _ - (got '$PREFIX')"
(( ${#PROFILES[@]} )) || PROFILES=("")

if (( CHECK_CONFIG )); then
    echo "Settings file: $CONFIG_FILE"
    for k in "${REQUIRED_KEYS[@]}"; do printf '  %-12s = %s\n' "$k" "${CFG[$k]}"; done
    echo "  profiles in use : $(for p in "${PROFILES[@]}"; do printf '%s ' "${p:-default}"; done)"
    echo "  all-regions     : $ALL_REGIONS"
    echo "  regions in use  : ${REGIONS[*]:-(profile default)}"
    echo "  identifiers     : ${IDENTIFIERS[*]:-(all)}"
    echo "  account names   : ${#ACCOUNT_NAMES[@]}"
    echo "Settings OK"
    exit 0
fi

for t in aws jq; do command -v "$t" >/dev/null 2>&1 || die 2 "Required tool not found: $t"; done

# log-file: copy every stderr line into the log (kept open on fd 3 so the report on stdout stays clean).
if [[ -n "$LOG_FILE" ]]; then
    mkdir -p "$(dirname -- "$LOG_FILE")" 2>/dev/null || true
    exec 3> >(tee -a "$LOG_FILE" >&2)
    exec 2>&3
fi

export AWS_MAX_ATTEMPTS="$MAX_ATTEMPTS" AWS_PAGER=""
WORK="$(mktemp -d "${TMPDIR:-/tmp}/aurora_pg_endpoints.XXXXXX")"
# The temp folder is left in place (nothing is deleted); it only holds raw AWS responses.

AWS_ERRORS=0
# awsc OUTFILE PROFILE REGION ARGS...: run a read-only AWS CLI call, JSON output, CR stripped (Git Bash).
awsc() {
    local out="$1" prof="$2" reg="$3"; shift 3
    local -a a=(--output json --cli-connect-timeout "$AWS_TIMEOUT" --cli-read-timeout "$AWS_TIMEOUT")
    [[ -n "$prof" ]] && a+=(--profile "$prof")
    [[ -n "$reg" ]] && a+=(--region "$reg")
    aws "$@" "${a[@]}" 2>"$out.err" | tr -d '\r' >"$out"
    local rc=${PIPESTATUS[0]}
    return "$rc"
}
err_of() { tr -d '\r\n' <"$1.err" 2>/dev/null | cut -c1-200; }

# regions_for PROFILE OUTFILE: write the regions to scan into OUTFILE.list
regions_for() {
    local prof="$1" out="$2" d
    if [[ "$ALL_REGIONS" == yes ]]; then
        if awsc "$out" "$prof" "" ec2 describe-regions --query 'Regions[].RegionName'; then
            jq -r '.[]' "$out" | LC_ALL=C sort >"$out.list"; return 0
        fi
        log_warn "profile ${prof:-default}: ec2 describe-regions failed: $(err_of "$out")"
        return 1
    fi
    if (( ${#REGIONS[@]} )); then printf '%s\n' "${REGIONS[@]}" >"$out.list"; return 0; fi
    d="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}"
    if [[ -z "$d" ]]; then
        if [[ -n "$prof" ]]; then d="$(aws configure get region --profile "$prof" 2>/dev/null | tr -d '\r' || true)"
        else d="$(aws configure get region 2>/dev/null | tr -d '\r' || true)"; fi
    fi
    [[ -n "$d" ]] || { log_warn "profile ${prof:-default}: no region given (region= in the conf, -r, or the profile default)"; return 1; }
    printf '%s\n' "$d" >"$out.list"
}

# ---------------------------------------------------------------------------- collect
: >"$WORK/accounts.tsv"      # profile_index, account_id, alias
: >"$WORK/clusters.jsonl"    # scanned Aurora PostgreSQL clusters
: >"$WORK/globals.jsonl"     # global clusters seen from any account
declare -A ACCT_PROFILE=()   # account_id -> profile (first profile that logged in to it)
declare -a SCANNED_ACCOUNTS=()
USABLE=0

pi=-1
for prof in "${PROFILES[@]}"; do
    pi=$(( pi + 1 ))
    label="${prof:-default}"
    if ! awsc "$WORK/id_$pi.json" "$prof" "" sts get-caller-identity; then
        log_warn "profile $label: cannot log in: $(err_of "$WORK/id_$pi.json")"; AWS_ERRORS=$(( AWS_ERRORS + 1 )); continue
    fi
    acct="$(jq -r '.Account' "$WORK/id_$pi.json")"
    alias=""
    if awsc "$WORK/alias_$pi.json" "$prof" "" iam list-account-aliases; then
        alias="$(jq -r '.AccountAliases[0] // ""' "$WORK/alias_$pi.json")"
    fi
    USABLE=$(( USABLE + 1 ))
    printf '%s\t%s\t%s\n' "$pi" "$acct" "$alias" >>"$WORK/accounts.tsv"
    [[ -n "${ACCT_PROFILE[$acct]+x}" ]] || ACCT_PROFILE[$acct]="$prof"
    SCANNED_ACCOUNTS+=("$acct")
    log_info "profile $label: account $acct"

    # global clusters of this account (account-wide, so once per account)
    g_ok=true
    if awsc "$WORK/g_$pi.json" "$prof" "" rds describe-global-clusters; then
        jq -c --arg a "$acct" '.GlobalClusters[]? | {seen_in: $a, id: .GlobalClusterIdentifier,
              members: [(.GlobalClusterMembers // [])[] | {arn: .DBClusterArn, writer: (.IsWriter == true)}]}' \
              "$WORK/g_$pi.json" >>"$WORK/globals.jsonl"
    else
        g_ok=false; AWS_ERRORS=$(( AWS_ERRORS + 1 ))
        log_warn "profile $label: rds describe-global-clusters failed: $(err_of "$WORK/g_$pi.json")"
    fi

    if ! regions_for "$prof" "$WORK/r_$pi"; then AWS_ERRORS=$(( AWS_ERRORS + 1 )); continue; fi
    while IFS= read -r reg; do
        [[ -n "$reg" ]] || continue
        if ! awsc "$WORK/c_${pi}_$reg.json" "$prof" "$reg" rds describe-db-clusters; then
            log_warn "profile $label $reg: rds describe-db-clusters failed: $(err_of "$WORK/c_${pi}_$reg.json")"
            AWS_ERRORS=$(( AWS_ERRORS + 1 )); continue
        fi
        n="$(jq --arg e "$ENGINE" '[.DBClusters[]? | select(.Engine == $e)] | length' "$WORK/c_${pi}_$reg.json")"
        (( n > 0 )) || continue
        log_info "profile $label $reg: $n Aurora PostgreSQL cluster(s)"
        jq -c --arg e "$ENGINE" --arg a "$acct" --arg r "$reg" --argjson g "$g_ok" \
            '.DBClusters[]? | select(.Engine == $e) | {account_id: $a, region: $r, id: .DBClusterIdentifier,
               arn: .DBClusterArn, engine_version: (.EngineVersion // ""), status: (.Status // ""),
               writer_endpoint: (.Endpoint // ""), reader_endpoint: (.ReaderEndpoint // ""),
               members: [(.DBClusterMembers // [])[] | {id: .DBInstanceIdentifier, writer: (.IsClusterWriter == true)}],
               global_ok: $g}' "$WORK/c_${pi}_$reg.json" >>"$WORK/clusters.jsonl"
    done <"$WORK/r_$pi.list"
done

(( USABLE > 0 )) || die 2 "No usable AWS profile"

# identifier filter: a cluster is kept when it matches any glob (or there is no filter)
match_id() {
    local id="$1" g
    (( ${#IDENTIFIERS[@]} )) || return 0
    for g in "${IDENTIFIERS[@]}"; do
        # The glob is unquoted on the right so prod-* matches as a pattern.
        # shellcheck disable=SC2053  # unquoted on purpose: the conf value is a glob (prod-*)
        [[ "$id" == $g ]] && return 0
    done
    return 1
}

jq -cs '.' "$WORK/globals.jsonl" >"$WORK/globals.json"

# describe_remote ACCOUNT REGION CLUSTER: describe a remote member in its own account / region (cached).
# Sets REMOTE_JSON to the cluster details, or "" when the call failed.
declare -A REMOTE_CACHE=()
describe_remote() {
    local acct="$1" r="$2" c="$3" key="$1|$2|$3" prof f
    if [[ -n "${REMOTE_CACHE[$key]+x}" ]]; then REMOTE_JSON="${REMOTE_CACHE[$key]}"; return 0; fi
    prof="${ACCT_PROFILE[$acct]}"
    f="$WORK/remote_$(printf '%s' "$key" | tr -c 'A-Za-z0-9' '_').json"
    REMOTE_JSON=""
    if awsc "$f" "$prof" "$r" rds describe-db-clusters --db-cluster-identifier "$c"; then
        REMOTE_JSON="$(jq -c '.DBClusters[0] // empty | {writer_endpoint: (.Endpoint // ""), reader_endpoint: (.ReaderEndpoint // ""),
             members: [(.DBClusterMembers // [])[] | {id: .DBInstanceIdentifier, writer: (.IsClusterWriter == true)}]}' "$f")"
    fi
    if [[ -z "$REMOTE_JSON" ]]; then
        log_warn "remote cluster $c ($acct $r): rds describe-db-clusters failed: $(err_of "$f")"
        AWS_ERRORS=$(( AWS_ERRORS + 1 ))
    fi
    REMOTE_CACHE[$key]="$REMOTE_JSON"
}

: >"$WORK/rows.jsonl"
while IFS= read -r cl; do
    [[ -n "$cl" ]] || continue
    cid="$(jq -r '.id' <<<"$cl")"
    match_id "$cid" || continue
    carn="$(jq -r '.arn' <<<"$cl")"
    gm="$(jq -c --arg arn "$carn" '[.[] | . as $g | .members[] | select(.arn == $arn) | {gid: $g.id, writer: .writer, members: $g.members}] | .[0] // empty' "$WORK/globals.json")"
    remotes="[]"; notes=""
    gid=""; grole="standalone"
    add_note() { if [[ -z "$notes" ]]; then notes="$1"; else notes="$notes; $1"; fi; }
    if [[ -n "$gm" ]]; then
        gid="$(jq -r '.gid' <<<"$gm")"
        if [[ "$(jq -r '.writer' <<<"$gm")" == true ]]; then grole="primary"; else grole="secondary"; fi
        while IFS= read -r m; do
            [[ -n "$m" ]] || continue
            marn="$(jq -r '.arn' <<<"$m")"; mwriter="$(jq -r '.writer' <<<"$m")"
            [[ "$marn" == "$carn" ]] && continue
            # arn:partition:rds:region:account:cluster:name
            IFS=':' read -r _ _ _ mreg macct _ mcid <<<"$marn"
            if [[ "$mwriter" == true ]]; then mrole="primary"; else mrole="secondary"; fi
            mprof_known=0; [[ -n "${ACCT_PROFILE[$macct]+x}" ]] && mprof_known=1
            rj=""
            if (( mprof_known )); then describe_remote "$macct" "$mreg" "$mcid"; rj="$REMOTE_JSON"; fi
            if [[ -n "$rj" ]]; then
                remotes="$(jq -c --argjson remotes "$remotes" --arg a "$macct" --arg r "$mreg" --arg c "$mcid" --arg role "$mrole" \
                    '. as $d | $remotes + [{account_id: $a, region: $r, cluster_id: $c, role: $role, fetched: true,
                       writer_endpoint: $d.writer_endpoint, reader_endpoint: $d.reader_endpoint, members: $d.members}]' <<<"$rj")"
            else
                remotes="$(jq -c --arg a "$macct" --arg r "$mreg" --arg c "$mcid" --arg role "$mrole" \
                    '. + [{account_id: $a, region: $r, cluster_id: $c, role: $role, fetched: false,
                       writer_endpoint: "", reader_endpoint: "", members: []}]' <<<"$remotes")"
                if (( mprof_known )); then add_note "Remote cluster $mcid in account $macct ($mreg) could not be read; endpoints and counts left blank"
                else add_note "Remote cluster $mcid in account $macct ($mreg): no AWS profile for that account; only global cluster details shown"; fi
            fi
        done < <(jq -c '.members[]' <<<"$gm")
        [[ "$grole" == secondary ]] && add_note "Secondary cluster: writer endpoint is read-only unless promoted"
    elif [[ "$(jq -r '.global_ok' <<<"$cl")" == false ]]; then
        grole="unknown"; add_note "Global clusters could not be listed for this account"
    fi
    jq -c --arg gid "$gid" --arg role "$grole" --argjson remotes "$remotes" --arg notes "$notes" \
        '. + {global_cluster_id: $gid, global_role: $role, remotes: $remotes, notes: $notes}' <<<"$cl" >>"$WORK/rows.jsonl"
done <"$WORK/clusters.jsonl"

# ---------------------------------------------------------------------------- report (CSV)
cat >"$WORK/report.jq" <<'JQ'
# Aurora PostgreSQL endpoints CSV: one row per cluster.
def cstr: if . == null then "" else tostring end;
# csvcell: all-digit values with a leading zero (account ID 000123456789) become ="..." so Excel keeps
# the zeros; other cells starting with = + @ - get a ' so spreadsheets do not run them as a formula.
def csvcell:
  cstr
  | if test("^0[0-9]+$") then "=\"\(.)\""
    elif test("^[=+@-]") then "'" + .
    else . end;
def csvrow: map(csvcell) | @csv;

($N[0]) as $N | ($A[0]) as $A | ($R[0]) as $R
| def aname($a): $N[$a] // $A[$a] // "";
# counts: writer / reader / total from the cluster members. A global secondary has no writer instance.
def counts($members; $role):
  ($members | length) as $t
  | (if $role == "secondary" then 0 else ([$members[] | select(.writer)] | length) end) as $w
  | {w: $w, r: ($t - $w), t: $t};
def remote_sorted: sort_by(.region, .account_id, .cluster_id);

[ $R[]
  | . as $c
  | counts(.members; .global_role) as $k
  | [ .account_id, aname(.account_id), .region, .id, .engine_version, .status,
      .writer_endpoint, .reader_endpoint, $k.w, $k.r, $k.t,
      .global_cluster_id, .global_role, (if .global_role == "secondary" then "no" else "yes" end),
      (.remotes | length),
      (.remotes | remote_sorted | map(.account_id) | join("; ")),
      (.remotes | remote_sorted | map(aname(.account_id)) | join("; ")),
      (.remotes | remote_sorted | map(.region) | join("; ")),
      (.remotes | remote_sorted | map(.cluster_id) | join("; ")),
      (.remotes | remote_sorted | map(.role) | join("; ")),
      (.remotes | remote_sorted | map(.writer_endpoint) | join("; ")),
      (.remotes | remote_sorted | map(.reader_endpoint) | join("; ")),
      (.remotes | remote_sorted | map(if .fetched then (counts(.members; .role).w | tostring) else "" end) | join("; ")),
      (.remotes | remote_sorted | map(if .fetched then (counts(.members; .role).r | tostring) else "" end) | join("; ")),
      (.remotes | remote_sorted | map(if .role == "secondary" then "no" else "yes" end) | join("; ")),
      .notes ]
  | {sort: (if $c.global_cluster_id != "" then [0, $c.global_cluster_id,
               (if $c.global_role == "primary" then 0 else 1 end), $c.region, $c.account_id, $c.id]
            else [1, "", 0, "", "", ""] end),
     tie: [$c.account_id, $c.region, $c.id], row: .}
]
| sort_by(.sort, .tie)
| (["account_id","account_name","region","cluster_id","engine_version","status",
    "writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances",
    "global_cluster_id","global_role","endpoint_writable",
    "remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role",
    "remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable",
    "notes"] | csvrow),
  (.[] | .row | csvrow)
JQ

jq -cs '.' "$WORK/rows.jsonl" >"$WORK/rows.json"
{ for k in "${!ACCOUNT_NAMES[@]}"; do printf '%s\t%s\n' "$k" "${ACCOUNT_NAMES[$k]}"; done; } \
    | jq -Rcs 'split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: (.[1:] | join("\t"))}) | from_entries' >"$WORK/names.json"
jq -Rn '[inputs | split("\t") | select(.[2] != "") | {key: .[1], value: .[2]}] | from_entries' <"$WORK/accounts.tsv" >"$WORK/aliases.json"

# jq include needs a module path; use -L with -f instead.
render() {
    jq -rn -L "$WORK" --slurpfile R "$WORK/rows.json" --slurpfile N "$WORK/names.json" --slurpfile A "$WORK/aliases.json" \
        -f "$WORK/report.jq" | tr -d '\r'
}

rows_n="$(jq 'length' "$WORK/rows.json")"
if [[ -n "$OUTPUT_DIR" ]]; then
    mkdir -p "$OUTPUT_DIR" || die 4 "Cannot create output folder: $OUTPUT_DIR"
    tag="$(printf '%s\n' "${SCANNED_ACCOUNTS[@]}" | LC_ALL=C sort -u | paste -sd_ -)"
    n_acct="$(printf '%s\n' "${SCANNED_ACCOUNTS[@]}" | LC_ALL=C sort -u | wc -l | tr -d ' ')"
    (( n_acct > 3 )) && tag="merged_${n_acct}_accounts"
    OUT="$(abspath "$OUTPUT_DIR")/${PREFIX}_${tag}_$(date '+%Y%m%d_%H%M%S').csv"
    render >"$OUT" || die 4 "Cannot write $OUT"
    log_info "$rows_n Aurora PostgreSQL cluster(s) reported"
    echo "CSV report: $OUT"
else
    render
    log_info "$rows_n Aurora PostgreSQL cluster(s) reported"
    echo "CSV report: printed to the screen (output-dir is empty)" >&2
fi
(( AWS_ERRORS == 0 )) || { log_warn "$AWS_ERRORS AWS call(s) failed; the report may be incomplete"; exit 3; }
exit 0
