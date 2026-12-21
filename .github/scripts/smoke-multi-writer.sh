#!/bin/sh
# End-to-end smoke test of two VDB server processes sharing one data directory.
# Checks cross-instance visibility, cross-instance constraints, solo WAL compaction, and reopen.
set -eu

binary=${1:?usage: smoke-multi-writer.sh <path-to-VDB-binary>}
scripts_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "${scripts_dir}/../.." && pwd)
binary=$(CDPATH= cd -- "$(dirname -- "$binary")" && pwd)/$(basename -- "$binary")
. "${scripts_dir}/smoke_lib.sh"

work=$(mktemp -d)
data_dir="${work}/data"
client="${work}/vdb_client"
pid_a=''
pid_b=''
port_a=''
port_b=''

cleanup() {
	if [ -n "$pid_b" ]; then
		stop_server "$pid_b"
	fi
	if [ -n "$pid_a" ]; then
		stop_server "$pid_a"
	fi
	rm -rf "$work"
}
trap cleanup EXIT INT TERM

v -cc gcc -o "$client" "${repo_root}/VDB/cmd/vdb_client/main.v"

VDB_MULTI_WRITER=true VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 "$binary" >"${work}/a.log" 2>&1 &
pid_a=$!
wait_port "${work}/a.log"
port_a=$port
wait_healthy "$binary" "$data_dir" "127.0.0.1:${port_a}"

VDB_MULTI_WRITER=true VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 "$binary" >"${work}/b.log" 2>&1 &
pid_b=$!
wait_port "${work}/b.log"
port_b=$port
wait_healthy "$binary" "$data_dir" "127.0.0.1:${port_b}"

printf 'TABLE.CREATE users/\n\tid /i64/ PRIMARY KEY NOT NULL/\n\tname /str//\nTABLE/\nDATA.INSERT INTO users/\n\tid /i64/ = 1/\n\tname /str/ = "Ada"/\nDATA/\n' >"${work}/create.vql"
"$client" 127.0.0.1 "$port_a" "AUTH ${password}" "@${work}/create.vql" >/dev/null

"$client" 127.0.0.1 "$port_b" "AUTH ${password}" 'DATA.QUERY name FROM users/' >"${work}/b_query.log"
grep -q 'ROW str:"Ada"' "${work}/b_query.log"

printf 'DATA.INSERT INTO users/\n\tid /i64/ = 2/\n\tname /str/ = "Bo"/\nDATA/\n' >"${work}/insert_b.vql"
"$client" 127.0.0.1 "$port_b" "AUTH ${password}" "@${work}/insert_b.vql" >/dev/null

"$client" 127.0.0.1 "$port_a" "AUTH ${password}" 'DATA.QUERY name FROM users/' >"${work}/a_query.log"
grep -q 'ROW str:"Ada"' "${work}/a_query.log"
grep -q 'ROW str:"Bo"' "${work}/a_query.log"

printf 'DATA.INSERT INTO users/\n\tid /i64/ = 1/\n\tname /str/ = "Dup"/\nDATA/\n' >"${work}/dup.vql"
if "$client" 127.0.0.1 "$port_b" "AUTH ${password}" "@${work}/dup.vql" >"${work}/dup.log" 2>&1; then
	echo 'duplicate primary key was accepted across writers' >&2
	exit 1
fi
grep -q 'unique constraint' "${work}/dup.log"

kill -TERM "$pid_b"
wait "$pid_b"
pid_b=''

i=0
while [ "$(stat -c %s "${data_dir}/data.wal" 2>/dev/null || echo 0)" -ne 0 ]; do
	i=$((i + 1))
	if [ "$i" -gt 150 ]; then
		echo 'solo WAL compaction did not run' >&2
		exit 1
	fi
	sleep 0.1
done

kill -TERM "$pid_a"
wait "$pid_a"
pid_a=''

VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 "$binary" >"${work}/single.log" 2>&1 &
pid_a=$!
wait_port "${work}/single.log"
port_a=$port
wait_healthy "$binary" "$data_dir" "127.0.0.1:${port_a}"
"$client" 127.0.0.1 "$port_a" "AUTH ${password}" 'DATA.QUERY name FROM users/' >"${work}/single_query.log"
grep -q 'ROW str:"Ada"' "${work}/single_query.log"
grep -q 'ROW str:"Bo"' "${work}/single_query.log"
kill -TERM "$pid_a"
wait "$pid_a"
pid_a=''

echo 'multi-writer smoke ok'
