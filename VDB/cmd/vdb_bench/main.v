// Benchmarks a running VDB server: a fixed request count plus a saturation ramp.
module main

import bench
import net
import os
import protocol
import sync.stdatomic
import time

struct VdbConn {
mut:
	conn    &net.TcpConn = unsafe { nil }
	decoder protocol.FrameDecoder
	buf     []u8
}

fn vdb_open(addr string, password string) !VdbConn {
	mut conn := net.dial_tcp(addr)!
	conn.set_read_timeout(10 * time.second)
	mut c := VdbConn{
		conn:    conn
		decoder: protocol.FrameDecoder{
			buf: []u8{}
		}
		buf:     []u8{len: 65536}
	}
	resp := c.request('AUTH ${password}')!
	if !resp.ok {
		return error('authentication failed: ${resp.error_message}')
	}
	return c
}

fn (mut c VdbConn) request(payload string) !protocol.DecodedResponse {
	c.conn.write(protocol.encode_frame(payload))!
	for {
		n := c.conn.read(mut c.buf)!
		if n == 0 {
			return error('connection closed')
		}
		payloads := c.decoder.feed(c.buf[..n])!
		if payloads.len > 0 {
			return protocol.decode_response(payloads[0])!
		}
	}
}

fn (mut c VdbConn) exec_vql(payload string) !protocol.DecodedResponse {
	resp := c.request(payload)!
	if !resp.ok {
		return error(resp.error_message)
	}
	return resp
}

fn select_by_id(mut c VdbConn, id int) ! {
	c.exec_vql('DATA.QUERY name, score FROM bench WHERE id /i64/ == ${id}/')!
}

fn setup(addr string, password string, rows int) ! {
	mut c := vdb_open(addr, password)!
	c.exec_vql('TABLE.CREATE bench/
	id /i64/ PRIMARY KEY NOT NULL/
	name /str/ NOT NULL/
	score /f64/ NOT NULL/
TABLE/')!
	for id := 1; id <= rows; id++ {
		c.exec_vql('DATA.INSERT INTO bench/
	id /i64/ = ${id}/
	name /str/ = "user-${id}"/
	score /f64/ = ${id}.5/
DATA/')!
	}
	c.exec_vql('INDEX.CREATE bench_id ON bench (id)/')!
	c.conn.close() or {}
}

fn ramp_worker(addr string, password string, rows int, stop &stdatomic.AtomicVal[int], done chan bench.WorkerOutcome) {
	mut conn := vdb_open(addr, password) or {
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
	conn.conn.close() or {}
	done <- bench.WorkerOutcome{
		ops:       ops
		errors:    errors
		latencies: latencies
	}
}

fn main() {
	addr := bench.arg_value('addr', '127.0.0.1:7680')
	password := bench.arg_value('password', '')
	requests := bench.arg_int('requests', 20000)
	rows := bench.arg_int('rows', 1000)
	step_seconds := bench.arg_int('step-seconds', 2)
	max_conc := bench.arg_int('max-concurrency', 32)
	out_path := bench.arg_value('out', '')
	setup(addr, password, rows) or {
		eprintln('setup failed: ${err.msg()}')
		exit(1)
	}
	mut conn := vdb_open(addr, password) or {
		eprintln('connect failed: ${err.msg()}')
		exit(1)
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
	conn.conn.close() or {}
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
			go ramp_worker(addr, password, rows, stop, done)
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
		db:                    'vdb'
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
