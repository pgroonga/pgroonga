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

EXPLAIN (COSTS OFF)
SELECT * FROM items WHERE id IN (2, 3, 5);

SELECT * FROM items WHERE id IN (2, 3, 5);

DROP TABLE items;
