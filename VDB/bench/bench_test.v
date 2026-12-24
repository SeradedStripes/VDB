module bench

fn test_next_id_rotates() {
	assert next_id(1, 3) == 2
	assert next_id(3, 3) == 1
	assert next_id(0, 5) == 1
}

fn test_latency_percentiles() {
	mut lat := Latencies{}
	for i := 1; i <= 100; i++ {
		lat.record(i64(i))
	}
	assert lat.count() == 100
	assert lat.percentile(50) == 51
	assert lat.percentile(95) == 96
	assert lat.percentile(99) == 100
	assert lat.percentile(0) == 1
	mut empty := Latencies{}
	assert empty.percentile(50) == 0
	lat.merge([i64(200), 300])
	assert lat.count() == 102
	assert lat.percentile(100) == 300
}

fn test_ramp_step_rate() {
	step := new_ramp_step(4, 1000, 0, 2000000)
	assert step.concurrency == 4
	assert step.ops == 1000
	assert step.ops_per_sec == 500.0
	zero := new_ramp_step(1, 10, 0, 0)
	assert zero.ops_per_sec == 0
}

fn test_report_rendering() {
	report := BenchReport{
		db:                    'vdb'
		requests:              100
		errors:                2
		duration_us:           1000000
		ops_per_sec:           100.0
		p50_us:                50
		p95_us:                150
		p99_us:                2000
		ramp:                  [
			new_ramp_step(1, 500, 0, 1000000),
			new_ramp_step(2, 0, 3, 1000000),
		]
		max_clean_ops_per_sec: 500.0
		max_clean_concurrency: 1
		insert_requests:       100
		insert_errors:         1
		insert_duration_us:    500000
		insert_ops_per_sec:    200.0
		insert_p50_us:         4000
		insert_p95_us:         6000
		insert_p99_us:         9000
		resources:             ResourceUsage{
			max_rss_kb:   1024
			cpu_ms_total: 250
			samples:      20
		}
	}
	json := report.to_json()
	assert json.contains('"db":"vdb"')
	assert json.contains('"requests":100')
	assert json.contains('"p50_us":50')
	assert json.contains('"insert_requests":100')
	assert json.contains('"insert_ops_per_sec":200.0')
	assert json.contains('"insert_p99_us":9000')
	assert json.contains('"max_rss_kb":1024')
	assert json.contains('"concurrency":2')
	md := report.to_markdown()
	assert md.contains('### vdb')
	assert md.contains('p50 / p95 / p99')
	assert md.contains('insert p50 / p95 / p99')
	assert md.contains('4.0 ms')
	assert md.contains('2.0 ms')
	assert md.contains('| 2 | 0 | 3 |')
}
