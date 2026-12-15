# Aurora PostgreSQL endpoints report

`aurora_pg_endpoints_report.sh` lists every Aurora PostgreSQL cluster (engine `aurora-postgresql`) across
your AWS accounts and regions, with its writer and reader endpoints and how many writer and reader
instances it has. For a cluster that is part of an Aurora global database, the same row shows the other
member cluster(s): account, region, cluster, endpoints and counts.

READ-ONLY: it only runs `sts get-caller-identity`, `iam list-account-aliases`, `ec2 describe-regions`,
`rds describe-db-clusters`, `rds describe-db-instances` and `rds describe-global-clusters`.

Output is one CSV file. Needs bash 4+, the AWS CLI and jq. Runs on Linux and in Git Bash on Windows.

## Setup

1. Set up one AWS CLI profile per account, the same way as for the RDS compliance reports. Each profile
   assumes the cross-account read role of that account (in `~/.aws/config`).
2. Edit `aurora_pg_endpoints_report.conf` next to the script: `profile=`, the regions, and the account names.
   Every setting is in that one file; the script has no built-in values.
3. Check it: `./aurora_pg_endpoints_report.sh --check-config`

## Run

```
./aurora_pg_endpoints_report.sh                  # settings from the conf file
./aurora_pg_endpoints_report.sh -P prod,dr        # only these profiles
./aurora_pg_endpoints_report.sh -r us-east-1     # only this region
./aurora_pg_endpoints_report.sh -i 'prod-*'      # only clusters matching the name
./aurora_pg_endpoints_report.sh -o ''            # print the CSV instead of writing a file
```

The full path of the CSV is printed at the end: `<output-dir>/<prefix>_<accounts>_YYYYmmdd_HHMMSS.csv`.
See [EXAMPLES.md](EXAMPLES.md) for sample output.

## CSV columns

One row per cluster, header first.

| # | Column | Meaning |
|---|---|---|
| 1 | account_id | Account of the cluster |
| 2 | account_name | Name from the conf, else the IAM account alias, else blank |
| 3 | region | Region of the cluster |
| 4 | cluster_id | Cluster identifier |
| 5 | engine_version | Engine version |
| 6 | status | Cluster status |
| 7 | writer_endpoint | Cluster (writer) endpoint |
| 8 | reader_endpoint | Reader endpoint |
| 9 | writer_count | Writer instances (0 for a global secondary) |
| 10 | reader_count | Reader instances |
| 11 | total_instances | All instances in the cluster |
| 12 | global_cluster_id | Global database id, blank if not in one |
| 13 | global_role | `standalone`, `primary`, `secondary`, or `unknown` if global databases could not be listed |
| 14 | endpoint_writable | `no` for a global secondary: its cluster endpoint is read-only until it is promoted |
| 15 | remote_count | Number of other member clusters in the global database |
| 16 | remote_account_id | Account of each remote member |
| 17 | remote_account_name | Name of each remote account |
| 18 | remote_region | Region of each remote member |
| 19 | remote_cluster_id | Cluster id of each remote member |
| 20 | remote_global_role | `primary` or `secondary` for each remote member |
| 21 | remote_writer_endpoint | Writer endpoint of each remote member |
| 22 | remote_reader_endpoint | Reader endpoint of each remote member |
| 23 | remote_writer_count | Writer instances of each remote member |
| 24 | remote_reader_count | Reader instances of each remote member |
| 25 | remote_endpoint_writable | `no` when the remote member is a secondary |
| 26 | notes | Read-only secondary endpoint, remote account with no profile, failed reads |

When a global database has more than one other member, the remote columns list them separated by `; `,
in the same order (by region) in every remote column.

A remote member is described in its own account and region through the profile that logged in to that
account. If no profile logged in to the remote account, the remote account, region, cluster and role come
from the global database listing, the endpoints and counts stay blank, and `notes` says so.

## Sort order

Clusters of the same global database are listed together: global databases first, ordered by global id,
and inside each one the primary first, then the secondaries by region. Standalone clusters follow,
sorted by account, region and cluster.

## Excel

Account ids with leading zeros (for example `000123456789`) are written as `="000123456789"` so Excel
keeps the zeros.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Report written |
| 1 | Usage error or bad settings |
| 2 | Missing tool (aws / jq) or no usable profile |
| 3 | Report written, but some AWS calls failed (see the warnings) |
| 4 | Could not write the output |

## Tests

`tests/run_tests.sh` runs the script against a mock AWS CLI (`tests/mock/aws`) with fixture data.
It needs python3 to read the CSV.
