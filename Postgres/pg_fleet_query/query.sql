-- Example query: replace with your own SELECT.
-- One SELECT (or WITH ... SELECT) that returns rows; the script adds
-- server, port, database and status columns in front of yours.
SELECT current_database() AS db,
       current_setting('server_version') AS pg_version,
       (SELECT count(*) FROM pg_stat_activity) AS connections;
