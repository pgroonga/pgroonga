#!/bin/bash

source_dir=$(cd $(dirname $0) && pwd)
top_source_dir=${source_dir}/..

: ${BUILD_DIR:=$(pwd)}

run()
{
  "$@"
  if test $? -ne 0; then
    echo "Failed $@"
    exit 1
  fi
}

# Tests in sql/wal/ need pgroonga.enable_wal = on in postgresql.conf.
# So they are run separately with a temporary instance that uses
# test/regression-wal.conf. Their results are written to ${BUILD_DIR}/wal/.
test_names=""
wal_test_names=""
add_test_name()
{
  local test_name="$1"
  case "${test_name}" in
    wal/*)
      mkdir -p ${BUILD_DIR}/wal/results/$(dirname ${test_name})
      wal_test_names="${wal_test_names} ${test_name}"
      ;;
    *)
      mkdir -p ${BUILD_DIR}/results/$(dirname ${test_name})
      test_names="${test_names} ${test_name}"
      ;;
  esac
}

while [ $# -gt 0 ]; do
  arg="$1"
  shift
  case "${arg}" in
    sql/*.sql)
      test_name=$(echo "${arg}" | sed -E -e 's,^sql/|\.sql,,g')
      expected_dir=${top_source_dir}/expected/$(dirname ${test_name})
      expected_path=${expected_dir}/$(basename ${test_name}).out
      if [ ! -f ${expected_path} ]; then
        mkdir -p ${expected_dir}
        touch ${expected_path}
      fi
      add_test_name ${test_name}
      ;;
    *)
      if [ -d "${arg}" ]; then
        for test_path in $(find ${arg} -name "*.sql"); do
          test_name=$(echo "${test_path}" | sed -E -e 's,^sql/|\.sql,,g')
          add_test_name ${test_name}
        done
      else
        add_test_name ${arg}
      fi
      ;;
  esac
done

meson compile -C ${BUILD_DIR}
if [ "${NEED_SUDO:-no}" = "yes" ]; then
  sudo -H meson install -C ${BUILD_DIR} --no-rebuild > /dev/null
else
  meson install -C ${BUILD_DIR} --no-rebuild > /dev/null
fi
PG_REGRESS_DIFF_OPTS="-u"
if diff --help | grep -q color; then
  PG_REGRESS_DIFF_OPTS="${PG_REGRESS_DIFF_OPTS} --color=always"
fi
export PG_REGRESS_DIFF_OPTS
pg_regress=$(pg_config --pkglibdir)/pgxs/src/test/regress/pg_regress
run_pg_regress()
{
  local output_dir="$1"
  shift
  ${pg_regress} \
    --bindir $(pg_config --bindir) \
    --dlpath ${BUILD_DIR} \
    --inputdir ${top_source_dir} \
    --outputdir ${output_dir} \
    --launcher ${source_dir}/short-pgappname \
    --load-extension pgroonga \
    "$@"
  local success=$?
  if [ ${success} != 0 ]; then
    cat ${output_dir}/regression.diffs
  fi
  return ${success}
}

if [ -z "${test_names}" ] && [ -z "${wal_test_names}" ]; then
  meson test -C ${BUILD_DIR} -v
  success=$?
  if [ ${success} != 0 ]; then
    cat ${BUILD_DIR}/regression.diffs ${BUILD_DIR}/wal/regression.diffs \
      2> /dev/null
  fi
  exit ${success}
fi

success=0
if [ -n "${test_names}" ]; then
  extra_regress_opts=()
  if [ -n "${TEMP_INSTANCE:-}" ]; then
    extra_regress_opts+=("--temp-instance=${TEMP_INSTANCE}")
  fi
  run_pg_regress ${BUILD_DIR} "${extra_regress_opts[@]}" ${test_names} ||
    success=$?
fi
if [ -n "${wal_test_names}" ]; then
  run_pg_regress ${BUILD_DIR}/wal \
    --temp-instance=${BUILD_DIR}/wal/tmp_check \
    --temp-config=${source_dir}/regression-wal.conf \
    --encoding=UTF8 \
    --no-locale \
    ${wal_test_names} ||
    success=$?
fi
exit ${success}
