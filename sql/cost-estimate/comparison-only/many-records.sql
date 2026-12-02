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
