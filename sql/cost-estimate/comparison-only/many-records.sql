CREATE TABLE items (
  id integer,
  project_id integer,
  title text
);

INSERT INTO items
  SELECT i, i % 10, 'title ' || i
    FROM generate_series(1, 10000) AS i;

CREATE INDEX pgroonga_index ON items
  USING pgroonga (id, project_id, title);
CREATE INDEX project_id_index ON items (project_id);

ANALYZE items;

-- Use the default value. A PGroonga index was used with it because
-- the number of index pages for PGroonga wasn't estimated.
SET random_page_cost = 4;

-- 10% of records match. B-tree is faster than PGroonga for this case.
EXPLAIN (COSTS OFF)
SELECT id FROM items WHERE project_id = 3;

RESET random_page_cost;

DROP TABLE items;

-- Debug: show values that affect cost estimation.
CREATE TABLE items (
  id integer,
  project_id integer,
  title text
);
INSERT INTO items
  SELECT i, i % 10, 'title ' || i
    FROM generate_series(1, 10000) AS i;
CREATE INDEX pgroonga_index ON items
  USING pgroonga (id, project_id, title);
CREATE INDEX project_id_index ON items (project_id);
ANALYZE items;
SET random_page_cost = 4;
SELECT name, setting FROM pg_settings
 WHERE name IN ('block_size', 'random_page_cost', 'seq_page_cost',
                'cpu_tuple_cost', 'cpu_index_tuple_cost',
                'cpu_operator_cost', 'effective_cache_size',
                'effective_io_concurrency')
 ORDER BY name;
SELECT relname, relpages, reltuples
  FROM pg_class
 WHERE relname IN ('items', 'pgroonga_index', 'project_id_index')
 ORDER BY relname;
SELECT n_distinct, most_common_freqs
  FROM pg_stats
 WHERE tablename = 'items' AND attname = 'project_id';
EXPLAIN SELECT id FROM items WHERE project_id = 3;
BEGIN;
DROP INDEX pgroonga_index;
EXPLAIN SELECT id FROM items WHERE project_id = 3;
ROLLBACK;
BEGIN;
DROP INDEX project_id_index;
EXPLAIN SELECT id FROM items WHERE project_id = 3;
SET LOCAL enable_bitmapscan = off;
SET LOCAL enable_seqscan = off;
EXPLAIN SELECT id FROM items WHERE project_id = 3;
ROLLBACK;
RESET random_page_cost;
DROP TABLE items;
