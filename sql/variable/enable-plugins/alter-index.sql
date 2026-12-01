CREATE TABLE memos (
  id integer,
  content text
);

CREATE INDEX pgrn_index ON memos
 USING pgroonga (content);

SET pgroonga.enable_plugins = off;

ALTER INDEX pgrn_index SET (plugins = 'query_expanders/tsv');

DROP TABLE memos;
