#!/bin/sh
# Runs the benchmark for one database target and writes results to benchmark-results/.
# Usage: benchmark.sh <vdb|postgres>
# Environment: BENCH_REQUESTS, BENCH_ROWS, BENCH_INSERTS, BENCH_STEP_SECONDS, BENCH_MAX_CONCURRENCY
set -eu

db=${1:?usage: benchmark.sh <vdb|postgres>}
scripts_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "${scripts_dir}/../.." && pwd)
cd "$repo_root"

results_dir="${repo_root}/benchmark-results"
mkdir -p "$results_dir"
work=$(mktemp -d)
server_pid=''
sampler_pid=''

cleanup() {
	if [ -n "$sampler_pid" ]; then
		kill "$sampler_pid" 2>/dev/null || true
		wait "$sampler_pid" 2>/dev/null || true
	fi
	if [ -n "$server_pid" ]; then
		kill -TERM "$server_pid" 2>/dev/null || true
		wait "$server_pid" 2>/dev/null || true
	fi
	rm -rf "$work"
}
trap cleanup EXIT INT TERM

requests=${BENCH_REQUESTS:-20000}
rows=${BENCH_ROWS:-100000}
inserts=${BENCH_INSERTS:-5000}
step_seconds=${BENCH_STEP_SECONDS:-2}
max_conc=${BENCH_MAX_CONCURRENCY:-32}
password='bench-password-16'

pid_args=''
client_args=''
if [ "$db" = 'vdb' ]; then
	# The server is built with the production flags used for dist builds.
	v -cc gcc -enable-globals -prod -o "${work}/VDB" VDB/main.v
	data_dir="${work}/data"
	VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=127.0.0.1:0 "${work}/VDB" >"${work}/server.log" 2>&1 &
	server_pid=$!
	port=''
	i=0
	while [ -z "$port" ]; do
		i=$((i + 1))
		if [ "$i" -gt 100 ]; then
			echo 'vdb server did not start' >&2
			cat "${work}/server.log" >&2
			exit 1
		fi
		port=$(sed -n 's/.*listening addr=[^ ]* port=\([0-9]*\).*/\1/p' "${work}/server.log" | tail -n 1)
		sleep 0.1
	done
	pid_args="--pid ${server_pid}"
	client_args="--addr 127.0.0.1:${port} --password ${password}"
	v -cc gcc -prod -o "${work}/bench" VDB/cmd/vdb_bench/main.v
elif [ "$db" = 'postgres' ]; then
	pgbin=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | head -n 1)
	if [ -z "$pgbin" ]; then
		echo 'postgresql server binaries not found' >&2
		exit 1
	fi
	pgdata="${work}/pgdata"
	pgport=$((20000 + $$ % 20000))
	"${pgbin}/initdb" -D "$pgdata" -U postgres -A trust >"${work}/initdb.log" 2>&1
	"${pgbin}/pg_ctl" -D "$pgdata" -l "${work}/pg.log" -o "-p ${pgport} -k ${work} -c listen_addresses=127.0.0.1 -c fsync=on" start >/dev/null
	server_pid=$(head -n 1 "${pgdata}/postmaster.pid")
	"${pgbin}/createdb" -h 127.0.0.1 -p "$pgport" -U postgres bench
	pid_args="--pattern postgres.*${pgdata}"
	client_args="--host 127.0.0.1 --port ${pgport} --user postgres --dbname bench"
	v -cc gcc -prod -o "${work}/bench" VDB/cmd/pg_bench/main.v
else
	echo "unknown benchmark target ${db}" >&2
	exit 2
fi

stop_file="${work}/sampler.stop"
resources_file="${work}/resources.txt"
sh "${scripts_dir}/bench_sample.sh" --out "$resources_file" --stop-file "$stop_file" $pid_args &
sampler_pid=$!

set +e
"${work}/bench" $client_args --requests "$requests" --rows "$rows" --inserts "$inserts" --step-seconds "$step_seconds" \
	--max-concurrency "$max_conc" --resources "$resources_file" --out "${results_dir}/${db}.json" \
	>"${results_dir}/${db}.md" 2>"${work}/client.err"
client_status=$?
set -e

touch "$stop_file"
wait "$sampler_pid" 2>/dev/null || true
sampler_pid=''

cat "${results_dir}/${db}.md"
cat "${work}/client.err" >&2
if [ "$client_status" -ne 0 ]; then
	echo "benchmark client for ${db} exited with ${client_status}" >&2
	exit "$client_status"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
	{
		echo "## Benchmark: ${db}"
		echo
		cat "${results_dir}/${db}.md"
	} >>"$GITHUB_STEP_SUMMARY"
fi
