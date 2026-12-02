CREATE TABLE items (
  id integer PRIMARY KEY,
  title text,
  content text
);

INSERT INTO items
  SELECT i, 'title ' || i, 'content ' || i
    FROM generate_series(1, 10000) AS i;

CREATE INDEX pgroonga_index ON items
  USING pgroonga (id, title, content);

ANALYZE items;

SET plan_cache_mode = force_generic_plan;

PREPARE select_by_id(integer) AS
  SELECT * FROM items WHERE id = $1;

EXPLAIN (COSTS OFF)
EXECUTE select_by_id(2);

EXECUTE select_by_id(2);

DEALLOCATE select_by_id;

RESET plan_cache_mode;

DROP TABLE items;
