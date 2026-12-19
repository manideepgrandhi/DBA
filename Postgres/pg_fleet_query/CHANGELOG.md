# Changelog

## v1.2.0 (2026-12-19)

- Statement timeout per query (`statement_timeout`, default 60s).
- Read-only guard: write/DDL queries refused unless `--allow-write`,
  plus `default_transaction_read_only=on` server-side.
- Retry failed servers (`retry_count`, `retry_delay`, `--retry`).
- Server groups: `group=prod+critical` tags in servers.txt, `--group`.
- Execution log per run in `logs/`, attached to the summary email,
  with retention cleanup.

## v1.1.0 (2026-12-19)

- Email: `--email` recipient override, results + errors CSV attached to the
  summary email by default (`attach_csv`, `--no-attach` to skip), sendmail
  MIME attachments with mailx fallback.
- Password: `--password-prompt` (hidden) and `--password-file` / conf
  `password_file` (chmod 600 checked), alongside `PGPASSWORD` and
  `~/.pgpass`. Precedence: prompt > file > environment > pgpass.

## v1.0.0 (2026-12-19)

- First release: run one SELECT query across servers from `servers.txt`,
  auto-detecting ports 5432 then 5434 (configurable), combined CSV output
  with server/port/database/status columns, per-server failures recorded
  in an errors CSV without stopping the run, dry-run, and an optional
  summary email via mailx/sendmail.
