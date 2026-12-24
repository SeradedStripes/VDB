module bench

import os

// The workload contract shared by every database driver:
// a table bench(id integer primary key, name text, score double)
// with point selects by id and single-row inserts.
pub const table_name = 'bench'

// Returns the value following --name in the arguments, or the fallback.
pub fn arg_value(name string, fallback string) string {
	for i := 0; i + 1 < os.args.len; i++ {
		if os.args[i] == '--${name}' {
			return os.args[i + 1]
		}
	}
	return fallback
}

// Returns the integer value following --name in the arguments, or the fallback.
pub fn arg_int(name string, fallback int) int {
	text := arg_value(name, '')
	if text.len == 0 {
		return fallback
	}
	return text.int()
}

// The next rotating row id for a worker.
pub fn next_id(current int, rows int) int {
	next := current + 1
	if next > rows {
		return 1
	}
	return next
}

// Latency samples in microseconds.
pub struct Latencies {
mut:
	us []i64
}

// Records one latency sample in microseconds.
pub fn (mut l Latencies) record(us i64) {
	l.us << us
}

// Appends every sample of another collector.
pub fn (mut l Latencies) merge(other []i64) {
	for v in other {
		l.us << v
	}
}

// Returns the number of samples.
pub fn (l Latencies) count() int {
	return l.us.len
}

fn (l Latencies) sorted() []i64 {
	mut sorted := l.us.clone()
	sorted.sort()
	return sorted
}

// Returns the nearest-rank percentile in microseconds.
pub fn (l Latencies) percentile(p f64) i64 {
	if l.us.len == 0 {
		return 0
	}
	sorted := l.sorted()
	mut rank := int((p / 100.0) * f64(sorted.len))
	if rank >= sorted.len {
		rank = sorted.len - 1
	}
	if rank < 0 {
		rank = 0
	}
	return sorted[rank]
}

// The outcome of one worker goroutine.
pub struct WorkerOutcome {
pub:
	ops       int
	errors    int
	latencies []i64
}

// One concurrency level of the saturation ramp.
pub struct RampStep {
pub:
	concurrency int
	ops         int
	errors      int
	duration_us i64
	ops_per_sec f64
}

// Creates a ramp step from merged worker outcomes and the measured duration.
pub fn new_ramp_step(concurrency int, ops int, errors int, duration_us i64) RampStep {
	secs := f64(duration_us) / 1000000.0
	mut rate := f64(0)
	if secs > 0 {
		rate = f64(ops) / secs
	}
	return RampStep{
		concurrency: concurrency
		ops:         ops
		errors:      errors
		duration_us: duration_us
		ops_per_sec: rate
	}
}

// Resource usage of the database server during the run, sampled from procfs.
pub struct ResourceUsage {
pub:
	max_rss_kb   i64
	cpu_ms_total i64
	samples      int
}

// The full benchmark report for one database.
pub struct BenchReport {
pub:
	db                    string
	requests              int
	errors                int
	duration_us           i64
	ops_per_sec           f64
	p50_us                i64
	p95_us                i64
	p99_us                i64
	ramp                  []RampStep
	max_clean_ops_per_sec f64
	max_clean_concurrency int
	insert_requests       int
	insert_errors         int
	insert_duration_us    i64
	insert_ops_per_sec    f64
	insert_p50_us         i64
	insert_p95_us         i64
	insert_p99_us         i64
	resources             ResourceUsage
}

fn json_escape(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
}

fn f64_1(v f64) string {
	return '${i64(v * 10.0) / 10}.${(i64(v * 10.0) % 10)}'
}

// Renders the report as a single JSON object.
pub fn (r BenchReport) to_json() string {
	mut out := '{"db":"${json_escape(r.db)}","requests":${r.requests},"errors":${r.errors},"duration_us":${r.duration_us},"ops_per_sec":${f64_1(r.ops_per_sec)},"p50_us":${r.p50_us},"p95_us":${r.p95_us},"p99_us":${r.p99_us},"max_clean_ops_per_sec":${f64_1(r.max_clean_ops_per_sec)},"max_clean_concurrency":${r.max_clean_concurrency},"insert_requests":${r.insert_requests},"insert_errors":${r.insert_errors},"insert_duration_us":${r.insert_duration_us},"insert_ops_per_sec":${f64_1(r.insert_ops_per_sec)},"insert_p50_us":${r.insert_p50_us},"insert_p95_us":${r.insert_p95_us},"insert_p99_us":${r.insert_p99_us},"resources":{"max_rss_kb":${r.resources.max_rss_kb},"cpu_ms_total":${r.resources.cpu_ms_total},"samples":${r.resources.samples}},"ramp":['
	for idx, step in r.ramp {
		if idx > 0 {
			out += ','
		}
		out += '{"concurrency":${step.concurrency},"ops":${step.ops},"errors":${step.errors},"duration_us":${step.duration_us},"ops_per_sec":${f64_1(step.ops_per_sec)}}'
	}
	out += ']}'
	return out
}

fn human_us(us i64) string {
	if us >= 1000 {
		return '${f64_1(f64(us) / 1000.0)} ms'
	}
	return '${us} us'
}

// Renders the report as a markdown section.
pub fn (r BenchReport) to_markdown() string {
	mut out := '### ${r.db}\n\n'
	out += '| metric | value |\n| --- | --- |\n'
	out += '| fixed requests | ${r.requests} |\n'
	out += '| fixed errors | ${r.errors} |\n'
	out += '| fixed throughput | ${f64_1(r.ops_per_sec)} req/s |\n'
	out += '| p50 / p95 / p99 | ${human_us(r.p50_us)} / ${human_us(r.p95_us)} / ${human_us(r.p99_us)} |\n'
	out += '| insert requests | ${r.insert_requests} |\n'
	out += '| insert errors | ${r.insert_errors} |\n'
	out += '| insert throughput | ${f64_1(r.insert_ops_per_sec)} req/s |\n'
	out += '| insert p50 / p95 / p99 | ${human_us(r.insert_p50_us)} / ${human_us(r.insert_p95_us)} / ${human_us(r.insert_p99_us)} |\n'
	out += '| max clean ramp throughput | ${f64_1(r.max_clean_ops_per_sec)} req/s at concurrency ${r.max_clean_concurrency} |\n'
	out += '| server max RSS | ${r.resources.max_rss_kb} KiB |\n'
	out += '| server CPU | ${r.resources.cpu_ms_total} ms |\n\n'
	out += '| concurrency | ops | errors | req/s |\n| --- | --- | --- | --- |\n'
	for step in r.ramp {
		out += '| ${step.concurrency} | ${step.ops} | ${step.errors} | ${f64_1(step.ops_per_sec)} |\n'
	}
	return out
}
