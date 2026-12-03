-- To load PGroonga
SELECT pgroonga_command('status')::json->0->0;

SET pgroonga.enable_wal_resource_manager = on;
