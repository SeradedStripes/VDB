module diagnostics

import metrics

fn test_collect_and_render() {
	mut r := metrics.new_registry()
	r.inc_counter('requests', 2)
	r.observe_histogram('lat', [10.0], 5.0)
	r.record_heatmap('ops', ['READ'], 0, [10.0], 5.0) or { panic(err.msg()) }
	snap := collect(r)
	assert snap.version == version
	assert snap.metrics.counters.len == 1
	assert snap.metrics.counters[0].value == 2
	text := render_text(snap)
	assert text.contains('vdb diagnostics version=')
	assert text.contains('requests=2')
	assert text.contains('READ')
	json := render_json(snap)
	assert json.contains('"version":"0.0.1"')
	assert json.contains('"counters":{"requests":2}')
	assert json.contains('"heatmaps"')
}

fn test_report_helpers() {
	mut r := metrics.new_registry()
	r.inc_counter('hits', 1)
	assert report_text(r).contains('hits=1')
	assert report_json(r).contains('"hits":1')
}
