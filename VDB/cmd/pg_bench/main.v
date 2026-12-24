// Benchmarks a running PostgreSQL server with the same workload as vdb_bench.
// Requires libpq at build time.
module main

import bench
import db.pg
import os
import sync.stdatomic
import time

fn pg_config() pg.Config {
	return pg.Config{
		host:     bench.arg_value('host', '127.0.0.1')
		port:     bench.arg_int('port', 5432)
		user:     bench.arg_value('user', 'postgres')
		password: bench.arg_value('password', '')
		dbname:   bench.arg_value('dbname', 'bench')
	}
}

fn select_by_id(mut conn pg.Conn, id int) ! {
	_ = conn.exec_param('SELECT name, score FROM bench WHERE id = $1', id.str())!
}

fn insert_row(mut conn pg.Conn, id int) ! {
	conn.exec_param_many('INSERT INTO bench (id, name, score) VALUES ($1, $2, $3)', [
		id.str(),
		'user-${id}',
		'${id}.5',
	])!
}

fn setup(cfg pg.Config, rows int) ! {
	mut conn := pg.connect_direct(cfg)!
	conn.exec_no_null('CREATE TABLE bench (id BIGINT PRIMARY KEY, name TEXT NOT NULL, score DOUBLE PRECISION NOT NULL)')!
	conn.exec_no_null('BEGIN')!
	for id := 1; id <= rows; id++ {
		insert_row(mut conn, id)!
	}
	conn.exec_no_null('COMMIT')!
	conn.close()!
}

fn ramp_worker(cfg pg.Config, rows int, stop &stdatomic.AtomicVal[int], done chan bench.WorkerOutcome) {
	mut conn := pg.connect_direct(cfg) or {
		done <- bench.WorkerOutcome{
			errors: 1
		}
		return
	}
	mut ops := 0
	mut errors := 0
	mut latencies := []i64{}
	mut next := 1
	for stop.load() == 0 {
		start := time.now().unix_micro()
		select_by_id(mut conn, next) or {
			errors++
			next = bench.next_id(next, rows)
			continue
		}
		latencies << time.now().unix_micro() - start
		ops++
		next = bench.next_id(next, rows)
	}
	conn.close() or {}
	done <- bench.WorkerOutcome{
		ops:       ops
		errors:    errors
		latencies: latencies
	}
}

fn main() {
	cfg := pg_config()
	requests := bench.arg_int('requests', 20000)
	rows := bench.arg_int('rows', 1000)
	inserts := bench.arg_int('inserts', 5000)
	step_seconds := bench.arg_int('step-seconds', 2)
	max_conc := bench.arg_int('max-concurrency', 32)
	out_path := bench.arg_value('out', '')
	setup(cfg, rows) or {
		eprintln('setup failed: ${err.msg()}')
		exit(1)
	}
	mut conn := pg.connect_direct(cfg) or {
		eprintln('connect failed: ${err.msg()}')
		exit(1)
	}
	mut insert_latencies := bench.Latencies{}
	mut insert_errors := 0
	insert_start := time.now().unix_micro()
	for ins := 0; ins < inserts; ins++ {
		t0 := time.now().unix_micro()
		insert_row(mut conn, rows + 1 + ins) or { insert_errors++ }
		insert_latencies.record(time.now().unix_micro() - t0)
	}
	insert_duration_us := time.now().unix_micro() - insert_start
	mut insert_rate := f64(0)
	if insert_duration_us > 0 {
		insert_rate = f64(inserts) / (f64(insert_duration_us) / 1000000.0)
	}
	mut latencies := bench.Latencies{}
	mut errors := 0
	mut next := 1
	start := time.now().unix_micro()
	for req := 0; req < requests; req++ {
		t0 := time.now().unix_micro()
		select_by_id(mut conn, next) or { errors++ }
		latencies.record(time.now().unix_micro() - t0)
		next = bench.next_id(next, rows)
	}
	duration_us := time.now().unix_micro() - start
	conn.close() or {}
	mut ramp := []bench.RampStep{}
	mut max_clean_rate := f64(0)
	mut max_clean_conc := 0
	for conc in [1, 2, 4, 8, 16, 32] {
		if conc > max_conc {
			break
		}
		stop := stdatomic.new_atomic(0)
		done := chan bench.WorkerOutcome{cap: conc}
		for w := 0; w < conc; w++ {
			go ramp_worker(cfg, rows, stop, done)
		}
		time.sleep(time.second * step_seconds)
		stop.store(1)
		mut step_ops := 0
		mut step_errors := 0
		for r := 0; r < conc; r++ {
			outcome := <-done
			step_ops += outcome.ops
			step_errors += outcome.errors
		}
		step := bench.new_ramp_step(conc, step_ops, step_errors, i64(step_seconds) * 1000000)
		ramp << step
		if step_errors > 0 {
			break
		}
		if step.ops_per_sec > max_clean_rate {
			max_clean_rate = step.ops_per_sec
			max_clean_conc = conc
		}
	}
	secs := f64(duration_us) / 1000000.0
	mut rate := f64(0)
	if secs > 0 {
		rate = f64(requests) / secs
	}
	mut resources := bench.ResourceUsage{}
	resources_path := bench.arg_value('resources', '')
	if resources_path.len > 0 && os.exists(resources_path) {
		content := os.read_file(resources_path) or { '' }
		parts := content.trim_space().split(' ')
		if parts.len == 3 {
			resources = bench.ResourceUsage{
				max_rss_kb:   parts[0].i64()
				cpu_ms_total: parts[1].i64()
				samples:      parts[2].int()
			}
		}
	}
	report := bench.BenchReport{
		db:                    'postgres'
		requests:              requests
		errors:                errors
		duration_us:           duration_us
		ops_per_sec:           rate
		p50_us:                latencies.percentile(50)
		p95_us:                latencies.percentile(95)
		p99_us:                latencies.percentile(99)
		ramp:                  ramp
		max_clean_ops_per_sec: max_clean_rate
		max_clean_concurrency: max_clean_conc
		insert_requests:       inserts
		insert_errors:         insert_errors
		insert_duration_us:    insert_duration_us
		insert_ops_per_sec:    insert_rate
		insert_p50_us:         insert_latencies.percentile(50)
		insert_p95_us:         insert_latencies.percentile(95)
		insert_p99_us:         insert_latencies.percentile(99)
		resources:             resources
	}
	json := report.to_json()
	if out_path.len > 0 {
		os.write_file(out_path, json) or {
			eprintln('cannot write ${out_path}: ${err.msg()}')
			exit(1)
		}
	} else {
		println(json)
	}
	println(report.to_markdown())
}
