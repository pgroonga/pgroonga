CREATE TABLE memos (
  id integer,
  content text
);

CREATE INDEX pgrn_index ON memos
 USING pgroonga (content)
  WITH (plugins = 'query_expanders/tsv');

SET pgroonga.enable_plugins = off;

-- An existing index that uses plugins can be still rebuilt.
REINDEX INDEX pgrn_index;

SELECT pgroonga_command('object_exist QueryExpanderTSV')::json->>1;

DROP TABLE memos;
