#!/usr/bin/env ruby

require "find"
require "fileutils"
require "pathname"

def open_output(output_path)
  if output_path
    File.open(output_path, "w") do |output|
      yield(output)
    end
  else
    yield($stdout)
  end
end

# Tests in sql/wal/ are listed in the second schedule. They need
# pgroonga.enable_wal = on in postgresql.conf. So they are run with a
# temporary instance that uses test/regression-wal.conf. Their results
# are written to ${BUILD_DIR}/wal/.
def wal_test?(relative_path)
  relative_path.descend.first.to_s == "wal"
end

open_output(ARGV[0]) do |output|
  open_output(ARGV[1] || File::NULL) do |wal_output|
    source_dir = File.dirname(File.dirname(__FILE__))
    sql_dir_path = Pathname.new(File.join(source_dir, "sql"))
    build_dir = ENV["BUILD_DIR"]

    Find.find(sql_dir_path) do |entry|
      entry_path = Pathname.new(entry)
      relative_path = entry_path.relative_path_from(sql_dir_path)

      if File.directory?(entry)
        results_directory = File.join("results", relative_path.to_s)
        if wal_test?(relative_path)
          results_directory = File.join("wal", results_directory)
        end
        if build_dir
          results_directory = File.join(build_dir, results_directory)
        end
        FileUtils.mkdir_p(results_directory)
      elsif File.file?(entry)
        next unless entry.end_with?(".sql")
        test_file = relative_path.sub_ext("")
        if wal_test?(relative_path)
          wal_output.puts("test: #{test_file}")
        else
          output.puts("test: #{test_file}")
        end
      end
    end
  end
end
