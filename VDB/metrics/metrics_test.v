module metrics

fn test_histogram_buckets_and_stats() {
	mut h := new_histogram('lat', [10.0, 50.0, 90.0])
	for i := 1; i <= 100; i++ {
		h.observe(f64(i))
	}
	assert h.count == 100
	assert h.buckets.len == 4
	assert h.buckets[0] == 10
	assert h.buckets[1] == 40
	assert h.buckets[2] == 40
	assert h.buckets[3] == 10
	assert h.mean() == 50.5
	assert h.min == 1.0
	assert h.max == 100.0
	assert h.percentile(50) == 50.0
	assert h.percentile(95) == 100.0
	assert h.percentile(0) == 1.0
}

fn test_histogram_empty() {
	h := new_histogram('empty', [1.0])
	assert h.mean() == 0.0
	assert h.percentile(99) == 0.0
}

fn test_heatmap_records_and_totals() {
	mut hm := new_heatmap('ops', ['READ', 'WRITE'], [10.0, 100.0])
	hm.record(0, 5.0) or { panic(err.msg()) }
	hm.record(0, 50.0) or { panic(err.msg()) }
	hm.record(1, 500.0) or { panic(err.msg()) }
	hm.record(1, 500.0) or { panic(err.msg()) }
	assert hm.total == 4
	assert hm.x_totals[0] == 2
	assert hm.x_totals[1] == 2
	assert hm.cells[1][2] == 2
	assert hm.y_totals[2] == 2
	hm.record(9, 1.0) or {
		assert err.msg().contains('out of range')
		return
	}
	assert false
}

fn test_heatmap_render_ascii() {
	mut hm := new_heatmap('ops', ['READ', 'WRITE'], [10.0, 100.0])
	hm.record(0, 5.0) or { panic(err.msg()) }
	hm.record(1, 500.0) or { panic(err.msg()) }
	hm.record(1, 500.0) or { panic(err.msg()) }
	rendered := hm.render_ascii()
	assert rendered.contains('READ')
	assert rendered.contains('WRITE')
	assert rendered.contains('total')
	assert rendered.contains('@')
}

fn test_registry_counters_and_gauges() {
	mut r := new_registry()
	r.inc_counter('requests', 3)
	r.inc_counter('requests', 2)
	r.inc_counter('errors', 1)
	assert r.counter('requests') == 5
	assert r.counter('missing') == 0
	r.set_gauge('conns', 4)
	r.add_gauge('conns', -1)
	r.add_gauge('queue', 7)
	assert r.gauge('conns') == 3
	assert r.gauge('queue') == 7
}

fn counter_worker(reg &Registry, done chan bool) {
	for i := 0; i < 1000; i++ {
		reg.inc_counter('hits', 1)
	}
	done <- true
}

fn test_registry_concurrent_counter() {
	mut r := new_registry()
	done := chan bool{cap: 8}
	for i := 0; i < 8; i++ {
		go counter_worker(r, done)
	}
	for i := 0; i < 8; i++ {
		_ = <-done
	}
	assert r.counter('hits') == 8000
}

fn test_registry_observe_and_heatmap() {
	mut r := new_registry()
	r.observe_histogram('lat', [10.0, 100.0], 5.0)
	r.observe_histogram('lat', [10.0, 100.0], 500.0)
	r.record_heatmap('ops', ['READ'], 0, [10.0], 5.0) or { panic(err.msg()) }
	snap := r.snapshot()
	assert snap.histograms.len == 1
	assert snap.histograms[0].count == 2
	assert snap.histograms[0].p50 == 10.0
	assert snap.heatmaps.len == 1
	assert snap.heatmaps[0].total == 1
}

fn test_render_text_and_json() {
	mut r := new_registry()
	r.inc_counter('requests', 2)
	r.set_gauge('conns', 1)
	r.observe_histogram('lat', [10.0], 42.0)
	r.record_heatmap('ops', ['READ', 'WRITE'], 1, [10.0], 42.0) or { panic(err.msg()) }
	snap := r.snapshot()
	text := render_text(snap)
	assert text.contains('counters:')
	assert text.contains('requests=2')
	assert text.contains('conns=1')
	assert text.contains('lat count=1')
	assert text.contains('WRITE')
	json := render_json(snap)
	assert json.contains('"counters":{"requests":2}')
	assert json.contains('"gauges":{"conns":1}')
	assert json.contains('"histograms"')
	assert json.contains('"heatmaps"')
	assert json.contains('"WRITE"')
	assert json.contains('"cells"')
}

fn test_snapshot_is_sorted() {
	mut r := new_registry()
	r.inc_counter('zebra', 1)
	r.inc_counter('alpha', 1)
	r.inc_counter('middle', 1)
	snap := r.snapshot()
	assert snap.counters[0].name == 'alpha'
	assert snap.counters[1].name == 'middle'
	assert snap.counters[2].name == 'zebra'
}
