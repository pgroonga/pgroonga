-- To load PGroonga
SELECT pgroonga_command('status')::json->0->0;

CREATE USER alice NOLOGIN;

SET SESSION AUTHORIZATION alice;
SET pgroonga.log_type = postgresql;
RESET SESSION AUTHORIZATION;

DROP USER alice;
