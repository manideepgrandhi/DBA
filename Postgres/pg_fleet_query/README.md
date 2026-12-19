# pg_fleet_query

Run one SQL query on many PostgreSQL / Aurora servers and save the combined
result as one CSV. Ports are auto-detected: **5432 first, then 5434**,
unless a server line gives its own port.

## Setup

1. Edit `servers.txt` — one server per line:

   ```
   db1.cluster-xxxx.ap-south-1.rds.amazonaws.com
   db2.cluster-xxxx.ap-south-1.rds.amazonaws.com:5434
   db3.cluster-xxxx.ap-south-1.rds.amazonaws.com,5432,appdb,app_user
   db4.cluster-xxxx.ap-south-1.rds.amazonaws.com appdb
   ```

   Fields after the host are optional, in order: port, database, user,
   plus `group=prod` or `group=prod+critical` tags. No port means
   auto-try the ports from `pg_fleet_query.conf`. `--group prod` runs
   only tagged servers.

2. Edit `pg_fleet_query.conf` for default database/user, ports to try,
   timeout, sslmode, output folder, and an optional summary email.

3. Password, in precedence order: `--password-prompt` (hidden prompt),
   `--password-file FILE` or conf `password_file` (first line, `chmod 600`),
   `PGPASSWORD`, then `~/.pgpass` as psql normally does. Never put the
   password itself in conf or `servers.txt`; the script never logs one.

## Example use cases

```sh
# 1. Default run: servers.txt + query.sql next to the script
./pg_fleet_query.sh

# 2. Ad-hoc query, no file editing
./pg_fleet_query.sh --query "SELECT current_setting('server_version') AS version"

# 3. Dormant users: not connected in 90 days (your pg_tle audit tables)
./pg_fleet_query.sh --sql-file dormant_users.sql --output dormant.csv

# 4. Different server list and output name
./pg_fleet_query.sh --servers prod_servers.txt --output prod_check.csv

# 5. Same query, specific database and user everywhere
./pg_fleet_query.sh --database appdb --user app_user --query "SELECT count(*) AS tables FROM pg_tables WHERE schemaname='public'"

# 6. Only try port 5434 this time
./pg_fleet_query.sh --ports "5434"

# 7. See the plan without connecting to anything
./pg_fleet_query.sh --dry-run

# 8. Test the summary email without contacting servers
./pg_fleet_query.sh --test-email --email dba@example.com

# 9. Email the summary with results + errors CSV attached
./pg_fleet_query.sh --email dba@example.com

# 10. Password from a protected file, alongside pgpass as fallback
./pg_fleet_query.sh --password-file ~/.pg_fleet_password

# 11. Prompt for the password once (hidden), nothing stored
./pg_fleet_query.sh --password-prompt

# 12. Only prod-tagged servers, retry failures twice
./pg_fleet_query.sh --group prod --retry 2

# 13. Longer statement timeout for a heavy report query
./pg_fleet_query.sh --statement-timeout 5min --sql-file heavy_report.sql
```

## Output

One combined CSV, `results_YYYYMMDD_HHMMSS.csv` unless `--output` is
given, with `server, port, database, status` in front of your query
columns:

```
server,port,database,status,pg_version,connections
db1...,5432,postgres,OK,16.4,23
db2...,5434,postgres,OK,15.8,7
```

A server that fails on every port, or whose query errors, does not stop
the run: it is recorded in `<output>.errors.csv` with the error text, the
summary prints OK/failed counts, and the exit code is non-zero if any
server failed. If `email_to` is set in conf (or `--email` is given), a
summary email is sent with the results and errors CSVs attached
(`attach_csv` in conf, `--no-attach` to skip), via sendmail MIME when
attaching, else mailx/sendmail auto-picked; `--no-email` opts out.

The query must be one `SELECT` / `WITH ... SELECT` returning rows; it is
wrapped in `COPY (...) TO STDOUT` for clean CSV quoting.

**Safety and reliability (v1.2).** A read-only guard refuses write/DDL
queries (including data-modifying CTEs) unless `--allow-write` is given,
and sessions run with `default_transaction_read_only=on` as a server-side
backstop. `statement_timeout` (default `60s`, conf or flag) stops a hung
query stalling the fleet. A failed server is retried `retry_count` times
(default 1) after `retry_delay` seconds. Servers can be tagged
`group=prod+critical` in `servers.txt` and selected with `--group`.

**Execution logs.** Every run writes `logs/pg_fleet_query_YYYYMMDD_HHMMSS.log`
with the query, servers, per-server result/rows/duration/attempts, and
summary, for future reference. The log is attached to the summary email
with the CSVs, and logs older than `log_retention_days` (default 30) are
deleted. `--no-log` skips it for one run. Note the log contains your query
text, so do not put literal passwords in queries.

## Tests

`bash tests/run_tests.sh` — offline, uses a fake `psql`, covers port
fallback 5432 → 5434, explicit ports, CSV header handling, error
recording, dry-run, and shellcheck.

## License

MIT. See [LICENSE](LICENSE).
