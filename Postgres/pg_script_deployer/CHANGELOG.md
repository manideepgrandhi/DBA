# Changelog

## 1.0.0
- First release: deploy the same ordered set of psql scripts from
  scripts/ to every server in servers.txt (auto port 5432/5434,
  group= tags), with plan display, approval gate, dry-run, per-server
  stop-on-failure while other servers continue, local deployment
  history log (no tracking table on any server) with checksum-based
  skip/resume, report CSV, execution logs with retention, and summary
  email with attachments.
