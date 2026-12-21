#!/bin/sh
# Shared helpers for the CI smoke scripts.
# This file is sourced, not executed.

password='test-password-16'

# Waits for the listening port to appear in a server log.
# Sets the global `port` variable to the last reported port.
wait_port() {
	log=$1
	i=0
	while ! grep -q 'listening addr=[^ ]* port=' "$log" 2>/dev/null; do
		i=$((i + 1))
		if [ "$i" -gt 100 ]; then
			echo "server did not report a listening port in ${log}" >&2
			cat "$log" >&2 2>/dev/null || true
			return 1
		fi
		sleep 0.1
	done
	port=$(sed -n 's/.*listening addr=[^ ]* port=\([0-9]*\).*/\1/p' "$log" | tail -n 1)
	if [ -z "$port" ]; then
		echo "could not parse listening port from ${log}" >&2
		return 1
	fi
}

# Waits until the server answers a healthcheck at the given address.
wait_healthy() {
	binary=$1
	data_dir=$2
	addr=$3
	i=0
	while ! VDB_PASSWORD=$password VDB_DATA_DIR=$data_dir VDB_LISTEN_ADDR=$addr "$binary" --healthcheck >/dev/null 2>&1; do
		i=$((i + 1))
		if [ "$i" -gt 100 ]; then
			echo "server at ${addr} did not become healthy" >&2
			return 1
		fi
		sleep 0.1
	done
}

# Sends SIGTERM and waits for a clean exit.
stop_server() {
	pid=$1
	kill -TERM "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
}
