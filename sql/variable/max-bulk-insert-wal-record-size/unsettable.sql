-- To load PGroonga
SELECT pgroonga_command('status')::json->0->0;

SET pgroonga.max_bulk_insert_wal_record_size = '1MB';
