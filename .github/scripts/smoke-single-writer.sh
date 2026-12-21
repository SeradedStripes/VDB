#!/bin/sh
# End-to-end smoke test of one VDB server process.
# Checks health, auth, VQL round-trips, directory locking, graceful checkpoint, and reopen.
set -eu

binary=${1:?usage: smoke-single-writer.sh <path-to-VDB-binary>}
scripts_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "${scripts_dir}/../.." && pwd)
binary=$(CDPATH= cd -- "$(dirname -- "$binary")" && pwd)/$(basename -- "$binary")
. "${scripts_dir}/smoke_lib.sh"

work=$(mktemp -d)
data_dir="${work}/data"
server_pid=''
port=''
client="${work}/vdb_client"
start_count=0

cleanup() {
	if [ -n "$server_pid" ]; then
		stop_server "$server_pid"
	fi
	rm -rf "$work"
}
trap cleanup EXIT INT TERM

v -cc gcc -o "$client" "${repo_root}/VDB/cmd/vdb_client/main.v"

start_server() {
	start_count=$((start_count + 1))
	log="${work}/server-${start_count}.log"
	VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 "$binary" >"$log" 2>&1 &
	server_pid=$!
	wait_port "$log"
	wait_healthy "$binary" "$data_dir" "127.0.0.1:${port}"
}

start_server

printf 'TABLE.CREATE users/\n\tid /i64//\n\tname /str//\nTABLE/\nDATA.INSERT INTO users/\n\tid /i64/ = 1/\n\tname /str/ = "Ada"/\nDATA/\n' >"${work}/create.vql"
"$client" 127.0.0.1 "$port" "AUTH ${password}" "@${work}/create.vql" 'DATA.QUERY name FROM users/' >"${work}/client.log"
grep -q 'ROW str:"Ada"' "${work}/client.log"

if "$client" 127.0.0.1 "$port" 'AUTH wrong-password-16' >"${work}/wrong.log" 2>&1; then
	echo 'wrong password was accepted' >&2
	exit 1
fi
grep -q 'ERR authentication failed' "${work}/wrong.log"

if VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 timeout 10 "$binary" >"${work}/second.log" 2>&1; then
	echo 'a second instance opened a locked directory' >&2
	exit 1
fi

kill -TERM "$server_pid"
wait "$server_pid"
server_pid=''
test -f "${data_dir}/data.snapshot"

start_server
"$client" 127.0.0.1 "$port" "AUTH ${password}" 'DATA.QUERY name FROM users/' >"${work}/client2.log"
grep -q 'ROW str:"Ada"' "${work}/client2.log"
kill -TERM "$server_pid"
wait "$server_pid"
server_pid=''

echo 'single-writer smoke ok'
