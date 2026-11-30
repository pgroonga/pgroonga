CREATE TABLE memos (
  id integer,
  content text
);

SET pgroonga.enable_plugins = off;

CREATE INDEX pgrn_index ON memos
 USING pgroonga (content)
  WITH (plugins = 'query_expanders/tsv');

DROP TABLE memos;
