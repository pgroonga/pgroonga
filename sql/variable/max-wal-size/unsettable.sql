-- To load PGroonga
SELECT pgroonga_command('status')::json->0->0;

SET pgroonga.max_wal_size = '1MB';
