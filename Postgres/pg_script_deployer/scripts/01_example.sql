-- Example weekly script. Make scripts idempotent where you can
-- (IF NOT EXISTS / CREATE OR REPLACE) so a re-run is harmless.
-- Rename/replace this file with your real scripts; filename order
-- is the deployment order on every server.
CREATE SCHEMA IF NOT EXISTS dba;
