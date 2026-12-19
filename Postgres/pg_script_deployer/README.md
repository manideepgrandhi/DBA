# pg_script_deployer

Deploy the same set of psql scripts to many PostgreSQL / Aurora
servers, in filename order — built for the weekly script deployment
that is painful to do manually server by server.

**No tracking table is created on any server.** History lives only in
a local log, `logs/deployment_history.csv`. A script already recorded
as APPLIED on a server with the same checksum is skipped on re-run, so
after fixing a failure you just re-run and it resumes where it
stopped. If a script changed since it was applied, the plan shows it
as CHANGED and it is deployed again after your approval.

## How it works

1. Drop the week's `.sql` files into `scripts/` — filename order is
   the deployment order (`01_...`, `02_...`). Same scripts go to
   every server.
2. List servers in `servers.txt` (auto port 5432 → 5434, `group=`
   tags supported, same format as pg_fleet_query).
3. Run the script. It displays the full plan (DEPLOY / SKIP /
   CHANGED per server × script) and asks for approval before
   changing anything. `--dry-run` shows the plan and connects to
   nothing; `--yes` skips the prompt for cron.
4. Each script runs with `psql -v ON_ERROR_STOP=1` in a single
   transaction (configurable), so a failing script rolls back as a
   unit where PostgreSQL allows it.
5. A failure stops the remaining scripts **on that server only** —
   other servers continue. Failed scripts are never marked applied.
6. You get a console summary, `deployment_report_<timestamp>.csv`,
   an execution log with full psql output per script, the history
   log, and a summary email with report + log attached (set
   `email_to` in conf; `--no-email` opts out, `--test-email` tests
   delivery without deploying).

Password: `--password-prompt` > `--password-file` > `PGPASSWORD` >
`~/.pgpass`. Never stored in conf, never logged.

## Example use cases

Weekly deployment, plan first:

```sh
cp ~/this-week/*.sql scripts/
./pg_script_deployer.sh --dry-run     # review the matrix
./pg_script_deployer.sh               # approve at the prompt
```

Staged rollout — prod group first, then everyone:

```sh
./pg_script_deployer.sh --group prod
./pg_script_deployer.sh               # prod scripts now SKIP
```

A script failed on two servers; fix it and resume (applied scripts
skip automatically):

```sh
./pg_script_deployer.sh
```

Force a full re-deploy (e.g. scripts are idempotent and you want
them re-applied everywhere):

```sh
./pg_script_deployer.sh --force
```

Cron / unattended, with password file and email:

```sh
./pg_script_deployer.sh --yes --password-file ~/.pg_deploy_pw \
    --email dba@example.com
```

Scripts that cannot run inside a transaction
(`CREATE INDEX CONCURRENTLY`, `VACUUM`):

```sh
./pg_script_deployer.sh --no-single-transaction
```

## Writing deployable scripts

- Make them idempotent where you can: `CREATE TABLE IF NOT EXISTS`,
  `CREATE OR REPLACE FUNCTION/VIEW`, `ADD COLUMN IF NOT EXISTS`.
  The history log prevents accidental re-runs, but `--force` and
  CHANGED scripts do re-run.
- Keep one logical change per file; order with numeric prefixes.
- Do not put passwords or secrets in scripts — psql output and the
  execution log would capture them.

## Configuration

All tunables live in `pg_script_deployer.conf`: ports, default
database/user, connect timeout, sslmode, statement timeout (default
off — DDL can run long), single-transaction on/off, email, log
folder and retention (history is never auto-deleted). Run
`./pg_script_deployer.sh --help` for every flag.

## Tests

`bash tests/run_tests.sh` — offline tests with a fake psql covering
dry-run, approval decline, failure-continues-to-other-servers,
skip/resume, changed-checksum re-deploy, `--force`, and connection
failure. No real server is contacted.

## Limits

- History is local to the machine/folder you run from. Run from one
  jump box so the log stays authoritative; if the log is lost,
  everything looks NEW and will deploy again (idempotent scripts
  make that safe).
- Single-transaction rollback cannot undo statements that commit
  implicitly or run outside transactions.
- Sequential execution; parallel jobs are a possible future flag.

MIT licensed. See CHANGELOG.md.
