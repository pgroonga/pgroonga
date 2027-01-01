require_relative "helpers/sandbox"

class PGroongaWALResourceManagerTestCase < Test::Unit::TestCase
  include Helpers::Sandbox

  def additional_configurations
    <<-CONFIG
enable_seqscan = no
pgroonga.enable_wal_resource_manager = yes
pgroonga.max_bulk_insert_wal_record_size = 10kB
    CONFIG
  end

  def shared_preload_libraries
    ["pgroonga_wal_resource_manager"]
  end

  def shared_preload_libraries_standby
    []
  end

  setup :setup_standby_db
  teardown :teardown_standby_db

  setup def setup_synchronous_replication
    stop_postgres
    @postgresql.append_configuration(<<-CONFIG)
synchronous_commit = remote_apply
synchronous_standby_names = 'standby'
    CONFIG
    start_postgres
  end

  def revert_synchronous_replication
    stop_postgres
    @postgresql.append_configuration(<<-CONFIG)
synchronous_commit = on
synchronous_standby_names = ''
    CONFIG
    start_postgres
  end

  # Nobody flushes and removes Groonga's WAL without
  # pgroonga_crash_safer. So we must not write Groonga's WAL.
  test "no Groonga WAL" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    assert_equal([], Dir.glob(File.join(@test_db_dir, "pgrn*.wal")))
  end

  # Groonga's WAL is removed when the changed object is flushed. So
  # remaining Groonga's WAL means that some changed objects aren't
  # flushed on standby.
  test "flush on standby" do
    run_sql("CREATE TABLE memos (content text, record jsonb);")
    run_sql("INSERT INTO memos VALUES " +
            "('PGroonga is good!', '{\"name\": \"PGroonga\"}');")
    # Bulk insert
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("CREATE INDEX memos_record ON memos USING pgroonga (record);")
    # Insert
    run_sql("INSERT INTO memos VALUES " +
            "('Groonga is good!', '{\"name\": \"Groonga\"}');")
    # Delete
    run_sql("DELETE FROM memos WHERE content &@ 'PGroonga';")
    run_sql("VACUUM memos;")
    # VACUUM doesn't wait for applying its WAL on standby.
    @postgresql_standby.wait_replay(@postgresql.current_wal_lsn)
    standby_test_db_dir = File.join(@postgresql_standby.dir,
                                    "base",
                                    File.basename(@test_db_dir))
    assert_equal([],
                 Dir.glob(File.join(standby_test_db_dir, "pgrn*.wal")))
  end

  # rm_cleanup isn't called when standby is stopped. We must finalize
  # Groonga on exit.
  test "finalize on stop" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    stop_postgres_standby
    pgroonga_log = @postgresql_standby.read_pgroonga_log
    pattern = /pgroonga: wal-resource-manager: (startup|cleanup|exit)/
    assert_equal([["startup"], ["exit"]],
                 pgroonga_log.scan(pattern),
                 pgroonga_log)
  end

  test "finalize on promotion" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    run_sql_standby("SELECT pg_promote();")
    stop_postgres_standby
    pgroonga_log = @postgresql_standby.read_pgroonga_log
    pattern = /pgroonga: wal-resource-manager: (startup|cleanup|exit)/
    assert_equal([["startup"], ["cleanup"]],
                 pgroonga_log.scan(pattern),
                 pgroonga_log)
  end

  # recovery.signal doesn't enable standby mode.
  test "archive recovery" do
    revert_synchronous_replication
    stop_postgres_standby
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    stop_postgres

    FileUtils.rm(File.join(@postgresql_standby.dir, "standby.signal"))
    FileUtils.touch(File.join(@postgresql_standby.dir, "recovery.signal"))
    wal_dir = File.join(@postgresql.dir, "pg_wal")
    @postgresql_standby.append_configuration(<<-CONFIG)
restore_command = 'cp "#{wal_dir}/%f" "%p"'
    CONFIG
    start_postgres_standby
    @postgresql_standby.wait_recovery

    select = "SELECT * FROM memos WHERE content &@ 'PGroonga';"
    assert_equal([<<-OUTPUT, ""], run_sql_standby(select))
#{select}
      content      
-------------------
 PGroonga is good!
(1 row)

    OUTPUT
  end

  test "pg_rewind" do
    @postgresql.append_configuration(<<-CONFIG)
wal_log_hints = on
    CONFIG
    revert_synchronous_replication
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    @postgresql_standby.wait_replay(@postgresql.current_wal_lsn)

    run_sql_standby("SELECT pg_promote();")
    run_sql("INSERT INTO memos VALUES ('Mroonga is good!');")
    run_sql_standby("INSERT INTO memos VALUES ('Groonga is good!');")
    run_sql_standby("CHECKPOINT;")

    stop_postgres
    @postgresql.rewind(@postgresql_standby)
    start_postgres
    @postgresql.wait_replay(@postgresql_standby.current_wal_lsn)

    select = "SELECT * FROM memos WHERE content &@ 'good';"
    assert_equal([<<-OUTPUT, ""], run_sql(select))
#{select}
      content      
-------------------
 PGroonga is good!
 Groonga is good!
(2 rows)

    OUTPUT
  end

  # Redo after a crash starts from the last restartpoint. If the
  # restartpoint is in the middle of building an index, Groonga files
  # are newer than the restartpoint.
  test "crash after checkpoint while building index" do
    run_sql(<<-SQL)
CREATE FUNCTION run_checkpoint() RETURNS void AS $$
BEGIN
  EXECUTE 'CHECKPOINT';
END;
$$ LANGUAGE plpgsql VOLATILE;
    SQL
    # CHECKPOINT isn't allowed in an IMMUTABLE function directly.
    run_sql(<<-SQL)
CREATE FUNCTION checkpoint_on(value text) RETURNS text AS $$
BEGIN
  IF value = 'checkpoint' THEN
    PERFORM public.run_checkpoint();
  END IF;
  RETURN value;
END;
$$ LANGUAGE plpgsql IMMUTABLE;
    SQL
    run_sql("CREATE TABLE memos (content text);")
    run_sql("INSERT INTO memos VALUES " +
            "('PGroonga is good!'), ('checkpoint'), ('Groonga is good!');")
    run_sql("CREATE INDEX memos_content ON memos " +
            "USING pgroonga (checkpoint_on(content));")
    # This creates a restartpoint for the checkpoint while building
    # the index.
    run_sql_standby("CHECKPOINT;")

    output, _ = run_sql_standby(<<-SELECT)
SELECT pid FROM pg_stat_activity WHERE backend_type = 'startup';
    SELECT
    pid = Integer(output[/\s+(\d+)$/, 1], 10)
    Process.kill(:KILL, pid)
    begin
      stop_postgres_standby
    rescue Helpers::CommandRunError
    end
    start_postgres_standby

    select = "SELECT * FROM memos WHERE checkpoint_on(content) &@ 'good';"
    assert_equal([<<-OUTPUT, ""], run_sql_standby(select))
#{select}
      content      
-------------------
 PGroonga is good!
 Groonga is good!
(2 rows)

    OUTPUT
  end

  test "text" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")

    select = "SELECT * FROM memos WHERE content &@ 'PGroonga'"
    output = <<-OUTPUT
EXPLAIN (COSTS OFF) #{select};
                    QUERY PLAN                     
---------------------------------------------------
 Bitmap Heap Scan on memos
   Recheck Cond: (content &@ 'PGroonga'::text)
   ->  Bitmap Index Scan on memos_content
         Index Cond: (content &@ 'PGroonga'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
      content      
-------------------
 PGroonga is good!
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "text[]" do
    run_sql("CREATE TABLE memos (contents text[]);")
    run_sql("CREATE INDEX memos_contents ON memos USING pgroonga (contents);")
    run_sql("INSERT INTO memos VALUES (ARRAY['PGroonga is good!']);")
    run_sql("INSERT INTO memos VALUES (ARRAY['PostgreSQL is good!']);")
    run_sql("INSERT INTO memos VALUES (ARRAY['Groonga is good!', 'PGroonga is fast!']);")

    disable_index_scan = "SET enable_indexscan = off"
    select = "SELECT * FROM memos WHERE contents &@ 'PGroonga'"
    output = <<-OUTPUT
#{disable_index_scan};
EXPLAIN (COSTS OFF) #{select};
                     QUERY PLAN                     
----------------------------------------------------
 Bitmap Heap Scan on memos
   Recheck Cond: (contents &@ 'PGroonga'::text)
   ->  Bitmap Index Scan on memos_contents
         Index Cond: (contents &@ 'PGroonga'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{disable_index_scan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
                 contents                 
------------------------------------------
 {"PGroonga is good!"}
 {"Groonga is good!","PGroonga is fast!"}
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_contents");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  # I don't know why we can create a PGroonga index for int[]...
  # PGroonga doesn't provide an operator class for int[]...
  test "int[]" do
    run_sql("CREATE TABLE users (scores int[]);")
    run_sql("CREATE INDEX users_scores ON users USING pgroonga (scores);")
    run_sql("INSERT INTO users VALUES (ARRAY[1, 2]);")
    run_sql("INSERT INTO users VALUES (ARRAY[20]);")
    run_sql("INSERT INTO users VALUES (ARRAY[2, 20, 200]);")

    disable_index_scan = "SET enable_indexscan = off"
    select = "SELECT * FROM users WHERE scores = ARRAY[2, 20, 200]"
    output = <<-OUTPUT
#{disable_index_scan};
EXPLAIN (COSTS OFF) #{select};
                       QUERY PLAN                       
--------------------------------------------------------
 Bitmap Heap Scan on users
   Recheck Cond: (scores = '{2,20,200}'::integer[])
   ->  Bitmap Index Scan on users_scores
         Index Cond: (scores = '{2,20,200}'::integer[])
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{disable_index_scan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
   scores   
------------
 {2,20,200}
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX users_scores");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "jsonb" do
    run_sql("CREATE TABLE memos (content jsonb);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('" + <<-JSON + "')");
{
  "string": "hello",
  "number": 1,
  "boolean": true,
  "array": [
    1,
    "hello",
    {
      "object": {
        "string": "world"
      }
    },
    false
  ]
}
    JSON

    disable_index_scan = "SET enable_indexscan = off"
    select = "SELECT jsonb_pretty(content) FROM memos WHERE content &@ 'Hello'"
    output = <<-OUTPUT
#{disable_index_scan};
EXPLAIN (COSTS OFF) #{select};
                   QUERY PLAN                   
------------------------------------------------
 Bitmap Heap Scan on memos
   Recheck Cond: (content &@ 'Hello'::text)
   ->  Bitmap Index Scan on memos_content
         Index Cond: (content &@ 'Hello'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{disable_index_scan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
           jsonb_pretty            
-----------------------------------
 {                                +
     "array": [                   +
         1,                       +
         "hello",                 +
         {                        +
             "object": {          +
                 "string": "world"+
             }                    +
         },                       +
         false                    +
     ],                           +
     "number": 1,                 +
     "string": "hello",           +
     "boolean": true              +
 }
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "jsonb: sequential search" do
    run_sql("CREATE TABLE memos (content jsonb);")
    run_sql("INSERT INTO memos VALUES ('" + <<-JSON + "')");
{
  "string": "hello",
  "number": 1,
  "boolean": true,
  "array": [
    1,
    "hello",
    {
      "object": {
        "string": "world"
      }
    },
    false
  ]
}
    JSON

    enable_seqscan = "SET enable_seqscan = yes"
    select = "SELECT jsonb_pretty(content) FROM memos WHERE content &@ 'Hello'"
    output = <<-OUTPUT
#{enable_seqscan};
EXPLAIN (COSTS OFF) #{select};
              QUERY PLAN              
--------------------------------------
 Seq Scan on memos
   Filter: (content &@ 'Hello'::text)
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{enable_seqscan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
           jsonb_pretty            
-----------------------------------
 {                                +
     "array": [                   +
         1,                       +
         "hello",                 +
         {                        +
             "object": {          +
                 "string": "world"+
             }                    +
         },                       +
         false                    +
     ],                           +
     "number": 1,                 +
     "string": "hello",           +
     "boolean": true              +
 }
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "name: Japanese" do
    run_sql("CREATE TABLE メモ (コンテンツ text);")
    run_sql("CREATE INDEX メモ_コンテンツ ON メモ USING pgroonga (コンテンツ);")
    run_sql("INSERT INTO メモ VALUES ('PGroonga is good!');")

    select = "SELECT * FROM メモ WHERE コンテンツ &@ 'PGroonga'"
    output = <<-OUTPUT
EXPLAIN (COSTS OFF) #{select};
                       QUERY PLAN                       
--------------------------------------------------------
 Bitmap Heap Scan on "メモ"
   Recheck Cond: ("コンテンツ" &@ 'PGroonga'::text)
   ->  Bitmap Index Scan on "メモ_コンテンツ"
         Index Cond: ("コンテンツ" &@ 'PGroonga'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
    コンテンツ     
-------------------
 PGroonga is good!
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX メモ_コンテンツ");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "options: tokenizer" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos " +
            "USING pgroonga (content) " +
            "WITH (tokenizer='TokenNgram(\"unify_alphabet\", false)');")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")

    select = "SELECT * FROM memos WHERE content &@ 'Groonga'"
    output = <<-OUTPUT
#{select};
      content      
-------------------
 PGroonga is good!
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "options: normalizer" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos " +
            "USING pgroonga (content) " +
            "WITH (normalizer='NormalizerNFKC100(\"unify_kana\", true)');")
    run_sql("INSERT INTO memos VALUES ('りんご');")
    run_sql("INSERT INTO memos VALUES ('リンゴ');")
    run_sql("INSERT INTO memos VALUES ('林檎');")

    select = "SELECT * FROM memos WHERE content &@ 'りんご'"
    output = <<-OUTPUT
#{select};
 content 
---------
 りんご
 リンゴ
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "options: token filters" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos " +
            "USING pgroonga (content) " +
            "WITH (token_filters='TokenFilterNFKC100(\"unify_kana\", true)');")
    run_sql("INSERT INTO memos VALUES ('りんご');")
    run_sql("INSERT INTO memos VALUES ('リンゴ');")
    run_sql("INSERT INTO memos VALUES ('林檎');")

    select = "SELECT * FROM memos WHERE content &@ 'りんご'"
    output = <<-OUTPUT
#{select};
 content 
---------
 りんご
 リンゴ
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "options: plugins" do
    run_sql("CREATE TABLE memos (content text);")
    begin
      run_sql(<<-CREATE_INDEX)
CREATE INDEX memos_content ON memos
 USING pgroonga (content)
  WITH (plugins = 'token_filters/stem',
        token_filters = 'TokenFilterStem');
      CREATE_INDEX
    rescue Helpers::CommandRunError => error
      if error.error.include?("cannot find plugin file")
        omit("token_filters/stem plugin isn't available")
      end
      raise
    end
    run_sql("INSERT INTO memos VALUES ('It works');")
    run_sql("INSERT INTO memos VALUES ('I work');")
    run_sql("INSERT INTO memos VALUES ('I worked');")

    disable_index_scan = "SET enable_indexscan = off"
    select = "SELECT * FROM memos WHERE content &@ 'work'"
    output = <<-OUTPUT
#{disable_index_scan};
EXPLAIN (COSTS OFF) #{select};
                  QUERY PLAN                   
-----------------------------------------------
 Bitmap Heap Scan on memos
   Recheck Cond: (content &@ 'work'::text)
   ->  Bitmap Index Scan on memos_content
         Index Cond: (content &@ 'work'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{disable_index_scan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))

    output = <<-OUTPUT
#{select};
 content  
----------
 It works
 I work
 I worked
(3 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("REINDEX INDEX memos_content");
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "delete" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    run_sql("INSERT INTO memos VALUES ('Groonga is good!');")

    select = "SELECT * FROM memos WHERE content &@ 'good'"
    output = <<-OUTPUT
#{select};
      content      
-------------------
 PGroonga is good!
 Groonga is good!
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

    run_sql("DELETE FROM memos WHERE content &@ 'PGroonga';")
    run_sql("VACUUM memos;")
    run_sql("INSERT INTO memos VALUES ('Groonga is very good!');")
    select = <<-SELECT
SELECT *
  FROM
    pgroonga_result_to_recordset(
      pgroonga_command(
        'select',
        ARRAY[
          'command_version', '3',
          'query', 'content:@good',
          'table', pgroonga_table_name('memos_content')
        ]
      )::jsonb
    ) AS record(
      _id bigint,
      _key bigint,
      content text
    )
    SELECT
    output = <<-OUTPUT
#{select};
 _id | _key |        content        
-----+------+-----------------------
   1 |    1 | Groonga is very good!
   2 |    2 | Groonga is good!
(2 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "truncate: in transaction" do
    run_sql(<<-SQL)
BEGIN TRANSACTION;

CREATE TABLE memos (content text);

INSERT INTO memos VALUES ('PGroonga is good!');

CREATE INDEX memos_content ON memos USING pgroonga (content);

TRUNCATE memos;

INSERT INTO memos VALUES ('Groonga is good!');
INSERT INTO memos VALUES ('PGroonga is very good!');

COMMIT;
    SQL

    disable_index_scan = "SET enable_indexscan = off"
    select = "SELECT * FROM memos WHERE content &@ 'PGroonga'"
    output = <<-OUTPUT
#{disable_index_scan};
EXPLAIN (COSTS OFF) #{select};
                    QUERY PLAN                     
---------------------------------------------------
 Bitmap Heap Scan on memos
   Recheck Cond: (content &@ 'PGroonga'::text)
   ->  Bitmap Index Scan on memos_content
         Index Cond: (content &@ 'PGroonga'::text)
(4 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{disable_index_scan};\n" +
                                 "EXPLAIN (COSTS OFF) #{select};"))

    output = <<-OUTPUT
#{select};
        content         
------------------------
 PGroonga is very good!
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))
  end

  test "cache: insert" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    sleep(1) # To ensure caching the next pgroonga_command('select') result

    select = <<-SELECT.chomp
SELECT pgroonga_command(
         'select',
         ARRAY['table', pgroonga_table_name('memos_content')]
       )::jsonb->1->0->0->0
    SELECT

    run_sql_standby do |input, output, error|
      input.puts("#{select};")
      input.flush
      result = <<-RESULT
#{select};
 ?column? 
----------
 1
(1 row)

      RESULT
      assert_equal([result, ""],
                   [
                     output.read_psql_output,
                     error.read_command_output,
                   ])
      run_sql("INSERT INTO memos VALUES ('PGroonga is very good!');")

      input.puts("#{select};")
      input.flush
      result = <<-RESULT
#{select};
 ?column? 
----------
 2
(1 row)

      RESULT
      assert_equal([result, ""],
                   [
                     output.read_psql_output,
                     error.read_command_output,
                   ])
    end
  end

  test "cache: delete" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('PGroonga is good!');")
    sleep(1) # To ensure caching the next pgroonga_command('select') result

    select = <<-SELECT.chomp
SELECT pgroonga_command(
         'select',
         ARRAY['table', pgroonga_table_name('memos_content'), 'cache', 'no']
       )::jsonb->1->0->0->0
    SELECT

    run_sql_standby do |input, output, error|
      input.puts("#{select};")
      input.flush
      result = <<-RESULT
#{select};
 ?column? 
----------
 1
(1 row)

      RESULT
      assert_equal([result, ""],
                   [
                     output.read_psql_output,
                     error.read_command_output,
                   ])
      run_sql("DELETE FROM memos;")
      # Use index scan to delete the deleted record from Groonga.
      # COMMIT waits for applying the deletion on standby because
      # pg_current_xact_id() assigns a transaction ID.
      run_sql("SET enable_bitmapscan = no;",
              "BEGIN;",
              "SELECT * FROM memos WHERE content &@ 'pgroonga';",
              "SELECT pg_current_xact_id();",
              "COMMIT;")

      input.puts("#{select};")
      input.flush
      result = <<-RESULT
#{select};
 ?column? 
----------
 0
(1 row)

      RESULT
      assert_equal([result, ""],
                   [
                     output.read_psql_output,
                     error.read_command_output,
                   ])
    end
  end

  test "random crash" do
    require_pgroonga_benchmark

    revert_synchronous_replication

    dir = File.join(@tmp_dir, "pgroonga-benchmark")
    standby_recovering = false
    pgroonga_benchmark = Thread.new do
      ENV["WIKIPEDIA_INSERT_N_PAGES"] = "1000"
      ENV["PGHOST"] = @postgresql.host
      ENV["PGPORT"] = @postgresql.port.to_s
      ENV["PGDATABASE"] = @test_db_name
      ENV["PGUSER"] = @postgresql.user
      config = PGroongaBenchmark::Config.new(dir)
      config.use_builtin_benchmark("wikipedia-insert")
      status = PGroongaBenchmark::Status.new(dir)
      processor = PGroongaBenchmark::Processor.new(config, status)
      processor.process do |n_jobs, n_remained_jobs|
        Thread.stop if standby_recovering
      end
    end

    while pgroonga_benchmark.alive?
      output, error = run_sql_standby(<<-SELECT)
SELECT pid FROM pg_stat_activity WHERE backend_type = 'startup';
      SELECT
      pid = Integer(output[/\s+(\d+)$/, 1], 10)
      Process.kill(:KILL, pid)
      begin
        @postgresql_standby.stop
      rescue Helpers::CommandRunError
      end
      standby_recovering = true
      # @postgresql_standby.remove_logs
      @postgresql_standby.start
      standby_recovering = false
      begin
        pgroonga_benchmark.run
      rescue ThreadError
        # pgroonga_benchmark may be finished
      end
    end
    pgroonga_benchmark.join

    # Wait for applying all WAL on standby. Standby may replay all WAL
    # from the beginning after the last restart. It may take a long time
    # on slow environments. So we wait while replaying is progressing.
    primary_lsn, = run_sql("SELECT pg_current_wal_lsn();")
    primary_lsn = primary_lsn[/^ (\h+\/\h+)$/, 1]
    applied = false
    output = nil
    previous_output = nil
    interval = 5
    loop do
      output, = run_sql_standby(<<-SELECT)
SELECT pg_last_wal_receive_lsn(),
       pg_last_wal_replay_lsn(),
       pg_last_wal_replay_lsn() >= '#{primary_lsn}'::pg_lsn AS applied;
      SELECT
      applied = output.include?("| t\n")
      break if applied
      break if output == previous_output
      previous_output = output
      sleep(interval)
    end
    assert_true(applied,
                "standby doesn't apply WAL until #{primary_lsn}: " +
                "no progress in #{interval} seconds:\n" +
                output +
                "PostgreSQL log:\n" +
                @postgresql_standby.read_log +
                "PGroonga log:\n" +
                @postgresql_standby.read_pgroonga_log)

    select = "SELECT id FROM pages WHERE content &@~ 'that';"
    assert_equal(run_sql(select), run_sql_standby(select))
  end

  test "pgroonga.max_bulk_insert_wal_record_size" do
    run_sql("CREATE TABLE memos (content text);")
    run_sql("CREATE INDEX memos_content ON memos USING pgroonga (content);")
    run_sql("INSERT INTO memos VALUES ('#{"aaaaa " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"bbbbb " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"ccccc " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"ddddd " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"eeeee " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"fffff " * 512}');")
    run_sql("INSERT INTO memos VALUES ('#{"ggggg " * 512}');")
    run_sql("REINDEX INDEX memos_content");

    select = "SELECT count(*) FROM memos WHERE content &@ 'ggggg'"
    output = <<-OUTPUT
EXPLAIN (COSTS OFF) #{select};
                   QUERY PLAN                   
------------------------------------------------
 Aggregate
   ->  Index Scan using memos_content on memos
         Index Cond: (content &@ 'ggggg'::text)
(3 rows)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("EXPLAIN (COSTS OFF) #{select};"))
    output = <<-OUTPUT
#{select};
 count 
-------
     1
(1 row)

    OUTPUT
    assert_equal([output, ""],
                 run_sql_standby("#{select};"))

  end
end
