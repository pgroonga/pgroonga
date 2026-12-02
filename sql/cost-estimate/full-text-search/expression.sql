CREATE TABLE memos (
  title text,
  content text
);

INSERT INTO memos VALUES ('PostgreSQL', 'PostgreSQL is a RDBMS.');
INSERT INTO memos VALUES ('Groonga', 'Groonga is fast full text search engine.');
INSERT INTO memos VALUES ('PGroonga', 'PGroonga is a PostgreSQL extension that uses Groonga.');

CREATE INDEX pgroonga_index ON memos
  USING pgroonga ((ARRAY[title, content]));

SET enable_seqscan = off;
SET enable_indexscan = off;
SET enable_bitmapscan = on;

-- The cost of the index scan for a PGroonga specific operator such as
-- &@~ must be 0 even for an expression index.
CREATE FUNCTION index_scan_total_cost(query text) RETURNS float8 AS $$
DECLARE
  plan json;
BEGIN
  EXECUTE 'EXPLAIN (FORMAT JSON) ' || query INTO plan;
  RETURN plan->0->'Plan'->'Plans'->0->>'Total Cost';
END;
$$ LANGUAGE plpgsql;

SELECT index_scan_total_cost(
  $$SELECT title FROM memos WHERE ARRAY[title, content] &@~ 'Groonga'$$
);

DROP FUNCTION index_scan_total_cost;

DROP TABLE memos;
