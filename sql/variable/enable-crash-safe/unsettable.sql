-- To load PGroonga
SELECT pgroonga_command('status')::json->0->0;

SET pgroonga.enable_crash_safe = on;
