#!/bin/sh
# Samples RSS and CPU of one or more processes from procfs until a stop file exists.
# Writes "max_rss_kb cpu_ms samples" atomically to the output file on every sample.
# CPU includes reaped children through the cutime/cstime fields of the parent.
# Usage: bench_sample.sh --out FILE --stop-file FILE [--pid PID]... [--pattern REGEX]
set -eu

out=''
stop_file=''
pids=''
pattern=''
while [ "$#" -gt 0 ]; do
	case $1 in
		--out)
			out=$2
			shift 2
			;;
		--stop-file)
			stop_file=$2
			shift 2
			;;
		--pid)
			pids="${pids} $2"
			shift 2
			;;
		--pattern)
			pattern=$2
			shift 2
			;;
		*)
			echo "bench_sample: unknown argument $1" >&2
			exit 2
			;;
	esac
done
if [ -z "$out" ] || [ -z "$stop_file" ]; then
	echo 'bench_sample: --out and --stop-file are required' >&2
	exit 2
fi

current_pids() {
	if [ -n "$pids" ]; then
		for pid in $pids; do
			echo "$pid"
		done
	fi
	if [ -n "$pattern" ]; then
		pgrep -f "$pattern" 2>/dev/null || true
	fi
}

sum_rss() {
	total=0
	for pid in $(current_pids | sort -u); do
		if [ -r "/proc/${pid}/status" ]; then
			rss=$(awk '/VmRSS/ {print $2}' "/proc/${pid}/status" 2>/dev/null || echo 0)
			total=$((total + ${rss:-0}))
		fi
	done
	echo "$total"
}

read_cpu_ticks() {
	total=0
	for pid in $(current_pids | sort -u); do
		if [ -r "/proc/${pid}/stat" ]; then
			ticks=$(awk '{print $14 + $15 + $16 + $17}' "/proc/${pid}/stat" 2>/dev/null || echo 0)
			total=$((total + ${ticks:-0}))
		fi
	done
	echo "$total"
}

clk=$(getconf CLK_TCK)
max_rss=0
samples=0
start_ticks=$(read_cpu_ticks)
tmp="${out}.tmp"
while [ ! -f "$stop_file" ]; do
	rss=$(sum_rss)
	if [ "$rss" -gt "$max_rss" ]; then
		max_rss=$rss
	fi
	samples=$((samples + 1))
	ticks=$(read_cpu_ticks)
	cpu_ms=$(((ticks - start_ticks) * 1000 / clk))
	printf '%s %s %s\n' "$max_rss" "$cpu_ms" "$samples" >"$tmp"
	mv "$tmp" "$out"
	sleep 0.05
done
