CREATE TABLE items (
  id integer PRIMARY KEY,
  title text,
  content text
);

INSERT INTO items
  SELECT i,
         'title ' || i,
         'content ' || i || CASE WHEN i % 2 = 0 THEN ' content' ELSE '' END
    FROM generate_series(1, 10000) AS i;

CREATE INDEX pgroonga_index ON items
  USING pgroonga (id, title, content);

ANALYZE items;

EXPLAIN (COSTS OFF)
SELECT id, pgroonga_score(tableoid, ctid)
  FROM items
 WHERE id IN (2, 3, 5) AND
       content &@~ 'content';

SELECT id, pgroonga_score(tableoid, ctid)
  FROM items
 WHERE id IN (2, 3, 5) AND
       content &@~ 'content'
 ORDER BY id;

DROP TABLE items;
