#!/bin/sh
# Builds a combined benchmark overview from per-database JSON results.
# Usage: benchmark-summary.sh [results-dir]
# The overview is written to stdout so the caller can append it to GITHUB_STEP_SUMMARY.
set -eu

results_dir=${1:-benchmark-results}

field() {
	file=$1
	key=$2
	if [ -f "$file" ]; then
		awk -v key="\"${key}\":" '{ i = index($0, key); if (i) { rest = substr($0, i + length(key)); split(rest, parts, "[,}]+"); print parts[1] } }' "$file"
	fi
}

with_dash() {
	if [ -z "$1" ]; then
		echo '-'
	else
		echo "$1"
	fi
}

human_us() {
	us=${1:-0}
	awk -v us="$us" 'BEGIN { if (us >= 1000) printf "%.1f ms", us / 1000; else printf "%s us", us }'
}

dbs='vdb postgres'
if [ -d "$results_dir" ]; then
	for file in "$results_dir"/*.json; do
		[ -f "$file" ] || continue
		name=$(basename "$file" .json)
		case " ${dbs} " in
			*" ${name} "*) ;;
			*) dbs="${dbs} ${name}" ;;
		esac
	done
fi

echo '## Benchmark overview'
echo
echo 'Each database ran the same fixed-request workload followed by a concurrency ramp.'
echo 'Insert latency is measured with single-row inserts into the seeded table.'
echo 'The ramp reports the highest throughput reached before errors started.'
echo
echo '| database | fixed requests | errors | fixed req/s | p50 | p95 | p99 | insert req/s | insert p50 | insert p99 | max clean req/s | at concurrency | max RSS KiB | CPU ms |'
echo '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |'

found=0
for db in $dbs; do
	json="${results_dir}/${db}.json"
	if [ ! -f "$json" ]; then
		echo "| ${db} | - | - | - | - | - | - | - | - | - | - | - | - | - |"
		continue
	fi
	found=1
	req=$(field "$json" requests)
	errs=$(field "$json" errors)
	fixed_rate=$(field "$json" ops_per_sec)
	p50=$(field "$json" p50_us)
	p95=$(field "$json" p95_us)
	p99=$(field "$json" p99_us)
	max_clean=$(field "$json" max_clean_ops_per_sec)
	max_conc=$(field "$json" max_clean_concurrency)
	rss=$(field "$json" max_rss_kb)
	cpu=$(field "$json" cpu_ms_total)
	p50_h=$(human_us "$p50")
	p95_h=$(human_us "$p95")
	p99_h=$(human_us "$p99")
	ins_rate=$(field "$json" insert_ops_per_sec)
	ins_p50=$(field "$json" insert_p50_us)
	ins_p99=$(field "$json" insert_p99_us)
	ins_p50_h=$(human_us "$ins_p50")
	ins_p99_h=$(human_us "$ins_p99")
	echo "| ${db} | $(with_dash "$req") | $(with_dash "$errs") | $(with_dash "$fixed_rate") | $p50_h | $p95_h | $p99_h | $(with_dash "$ins_rate") | $ins_p50_h | $ins_p99_h | $(with_dash "$max_clean") | $(with_dash "$max_conc") | $(with_dash "$rss") | $(with_dash "$cpu") |"
done

if [ "$found" -eq 0 ]; then
	echo
	echo 'No benchmark results were uploaded for this run.'
fi

for db in $dbs; do
	md="${results_dir}/${db}.md"
	if [ -f "$md" ]; then
		echo
		cat "$md"
	fi
done
