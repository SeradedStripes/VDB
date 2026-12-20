module metrics

import logging
import sync
import time
import types

// A numeric histogram over fixed bucket boundaries.
// Bucket i counts values greater than boundaries[i-1] and at most boundaries[i].
// The final bucket counts values above the last boundary.
pub struct Histogram {
pub:
	name       string
	boundaries []f64
pub mut:
	buckets    []u64
	count      u64
	sum        f64
	min        f64
	max        f64
	has_values bool
}

pub fn new_histogram(name string, boundaries []f64) Histogram {
	mut buckets := []u64{}
	for i := 0; i <= boundaries.len; i++ {
		buckets << 0
	}
	mut bounds := []f64{}
	for b in boundaries {
		bounds << b
	}
	return Histogram{
		name:       name
		boundaries: bounds
		buckets:    buckets
	}
}

fn bucket_for(boundaries []f64, value f64) int {
	for idx, boundary in boundaries {
		if value <= boundary {
			return idx
		}
	}
	return boundaries.len
}

pub fn (mut h Histogram) observe(value f64) {
	idx := bucket_for(h.boundaries, value)
	h.buckets[idx]++
	h.count++
	h.sum += value
	if !h.has_values {
		h.min = value
		h.max = value
		h.has_values = true
	} else {
		if value < h.min {
			h.min = value
		}
		if value > h.max {
			h.max = value
		}
	}
}

pub fn (h Histogram) mean() f64 {
	if h.count == 0 {
		return 0
	}
	return h.sum / f64(h.count)
}

// Estimates a percentile from bucket counts.
// The returned value is the upper boundary of the bucket containing the rank.
// The overflow bucket returns the observed maximum.
pub fn (h Histogram) percentile(p f64) f64 {
	if h.count == 0 {
		return 0
	}
	if p <= 0 {
		return h.min
	}
	target := p / 100.0 * f64(h.count)
	mut cumulative := u64(0)
	for idx, bucket_count in h.buckets {
		cumulative += bucket_count
		if f64(cumulative) >= target {
			if idx < h.boundaries.len {
				return h.boundaries[idx]
			}
			return h.max
		}
	}
	return h.max
}

// A two-dimensional count of values by category and value bucket.
pub struct Heatmap {
pub:
	name         string
	x_labels     []string
	y_boundaries []f64
pub mut:
	cells    [][]u64
	x_totals []u64
	y_totals []u64
	total    u64
}

pub fn new_heatmap(name string, x_labels []string, y_boundaries []f64) Heatmap {
	mut cells := [][]u64{}
	mut x_totals := []u64{}
	for x := 0; x < x_labels.len; x++ {
		mut row := []u64{}
		for y := 0; y <= y_boundaries.len; y++ {
			row << 0
		}
		cells << row
		x_totals << 0
	}
	mut y_totals := []u64{}
	for y := 0; y <= y_boundaries.len; y++ {
		y_totals << 0
	}
	mut labels := []string{}
	for label in x_labels {
		labels << label
	}
	mut bounds := []f64{}
	for b in y_boundaries {
		bounds << b
	}
	return Heatmap{
		name:         name
		x_labels:     labels
		y_boundaries: bounds
		cells:        cells
		x_totals:     x_totals
		y_totals:     y_totals
	}
}

pub fn (mut h Heatmap) record(x_idx int, value f64) ! {
	if x_idx < 0 || x_idx >= h.x_labels.len {
		return error('heatmap ${h.name}: category index ${x_idx} out of range')
	}
	y_idx := bucket_for(h.y_boundaries, value)
	h.cells[x_idx][y_idx]++
	h.x_totals[x_idx]++
	h.y_totals[y_idx]++
	h.total++
}

fn y_label(h Heatmap, y_idx int) string {
	if h.y_boundaries.len == 0 {
		return 'all'
	}
	if y_idx >= h.y_boundaries.len {
		return '>${types.format_float(h.y_boundaries[h.y_boundaries.len - 1])}'
	}
	if y_idx == 0 {
		return '<=${types.format_float(h.y_boundaries[0])}'
	}
	return '${types.format_float(h.y_boundaries[y_idx - 1])}-${types.format_float(h.y_boundaries[y_idx])}'
}

fn intensity_char(cell u64, max_cell u64) string {
	if max_cell == 0 || cell == 0 {
		return ' '
	}
	chars := [' ', '.', ':', '-', '=', '+', '*', '#', '%', '@']
	ratio := f64(cell) / f64(max_cell)
	mut idx := int(ratio * 9.0)
	if idx > 9 {
		idx = 9
	}
	if idx < 1 {
		idx = 1
	}
	return chars[idx]
}

// Renders the heatmap as an aligned ASCII grid.
// Columns are categories and rows are value buckets from high to low.
pub fn (h Heatmap) render_ascii() string {
	mut col_width := 3
	for label in h.x_labels {
		if label.len > col_width {
			col_width = label.len
		}
	}
	mut y_labels := []string{}
	mut y_width := 0
	for yi := 0; yi <= h.y_boundaries.len; yi++ {
		label := y_label(h, yi)
		y_labels << label
		if label.len > y_width {
			y_width = label.len
		}
	}
	mut max_cell := u64(0)
	for row in h.cells {
		for cell in row {
			if cell > max_cell {
				max_cell = cell
			}
		}
	}
	mut lines := []string{}
	mut header := ' '.repeat(y_width + 1)
	for xi, label in h.x_labels {
		_ = xi
		header += pad_right(label, col_width) + ' '
	}
	lines << header.trim_space()
	for yi := h.y_boundaries.len; yi >= 0; yi-- {
		mut line := pad_right(y_labels[yi], y_width) + ' '
		for xi := 0; xi < h.x_labels.len; xi++ {
			ch := intensity_char(h.cells[xi][yi], max_cell)
			left := (col_width - 1) / 2
			right := col_width - 1 - left
			line += ' '.repeat(left) + ch + ' '.repeat(right) + ' '
		}
		lines << line.trim_space()
	}
	mut footer := pad_right('total', y_width) + ' '
	for xi := 0; xi < h.x_labels.len; xi++ {
		footer += pad_right(h.x_totals[xi].str(), col_width) + ' '
	}
	lines << footer.trim_space()
	return lines.join('\n')
}

fn clone_cells(cells [][]u64) [][]u64 {
	mut out := [][]u64{}
	for row in cells {
		out << row.clone()
	}
	return out
}

fn pad_right(s string, width int) string {
	if s.len >= width {
		return s
	}
	return s + ' '.repeat(width - s.len)
}

// A point-in-time copy of one counter.
pub struct CounterSnapshot {
pub:
	name  string
	value u64
}

// A point-in-time copy of one gauge.
pub struct GaugeSnapshot {
pub:
	name  string
	value i64
}

// A point-in-time copy of one histogram with estimated percentiles.
pub struct HistogramSnapshot {
pub:
	name       string
	boundaries []f64
	buckets    []u64
	count      u64
	sum        f64
	mean       f64
	min        f64
	max        f64
	p50        f64
	p95        f64
	p99        f64
}

// A point-in-time copy of one heatmap.
pub struct HeatmapSnapshot {
pub:
	name         string
	x_labels     []string
	y_boundaries []f64
	cells        [][]u64
	x_totals     []u64
	y_totals     []u64
	total        u64
}

pub fn (h HeatmapSnapshot) to_heatmap() Heatmap {
	return Heatmap{
		name:         h.name
		x_labels:     h.x_labels.clone()
		y_boundaries: h.y_boundaries.clone()
		cells:        clone_cells(h.cells)
		x_totals:     h.x_totals.clone()
		y_totals:     h.y_totals.clone()
		total:        h.total
	}
}

// A point-in-time copy of every metric in a registry.
pub struct RegistrySnapshot {
pub:
	started_at     time.Time
	uptime_seconds f64
	counters       []CounterSnapshot
	gauges         []GaugeSnapshot
	histograms     []HistogramSnapshot
	heatmaps       []HeatmapSnapshot
}

// A thread-safe collection of named counters, gauges, histograms, and heatmaps.
@[heap]
pub struct Registry {
pub:
	started_at time.Time
pub mut:
	mu         &sync.Mutex
	counters   map[string]u64
	gauges     map[string]i64
	histograms map[string]Histogram
	heatmaps   map[string]Heatmap
}

// Creates an empty registry stamped with the creation time.
pub fn new_registry() &Registry {
	return &Registry{
		started_at: time.now()
		mu:         sync.new_mutex()
		counters:   map[string]u64{}
		gauges:     map[string]i64{}
		histograms: map[string]Histogram{}
		heatmaps:   map[string]Heatmap{}
	}
}

pub fn (mut r Registry) inc_counter(name string, delta u64) {
	r.mu.lock()
	r.counters[name] = r.counters[name] or { u64(0) } + delta
	r.mu.unlock()
}

pub fn (r &Registry) counter(name string) u64 {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.counters[name] or { u64(0) }
}

pub fn (mut r Registry) set_gauge(name string, value i64) {
	r.mu.lock()
	r.gauges[name] = value
	r.mu.unlock()
}

pub fn (mut r Registry) add_gauge(name string, delta i64) {
	r.mu.lock()
	r.gauges[name] = r.gauges[name] or { i64(0) } + delta
	r.mu.unlock()
}

pub fn (r &Registry) gauge(name string) i64 {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.gauges[name] or { i64(0) }
}

// Registers a histogram if the name is new.
pub fn (mut r Registry) register_histogram(name string, boundaries []f64) {
	r.mu.lock()
	if name !in r.histograms {
		r.histograms[name] = new_histogram(name, boundaries)
	}
	r.mu.unlock()
}

// Observes a value, creating the histogram with the given boundaries on first use.
pub fn (mut r Registry) observe_histogram(name string, boundaries []f64, value f64) {
	r.mu.lock()
	if name !in r.histograms {
		r.histograms[name] = new_histogram(name, boundaries)
	}
	mut h := r.histograms[name] or { new_histogram(name, boundaries) }
	h.observe(value)
	r.histograms[name] = h
	r.mu.unlock()
}

// Registers a heatmap if the name is new.
pub fn (mut r Registry) register_heatmap(name string, x_labels []string, y_boundaries []f64) {
	r.mu.lock()
	if name !in r.heatmaps {
		r.heatmaps[name] = new_heatmap(name, x_labels, y_boundaries)
	}
	r.mu.unlock()
}

// Records a heatmap observation, creating the heatmap on first use.
pub fn (mut r Registry) record_heatmap(name string, x_labels []string, x_idx int, y_boundaries []f64, value f64) ! {
	r.mu.lock()
	if name !in r.heatmaps {
		r.heatmaps[name] = new_heatmap(name, x_labels, y_boundaries)
	}
	mut h := r.heatmaps[name] or { new_heatmap(name, x_labels, y_boundaries) }
	h.record(x_idx, value) or {
		r.mu.unlock()
		return error(err.msg())
	}
	r.heatmaps[name] = h
	r.mu.unlock()
}

// Copies every metric into a deterministically sorted snapshot.
pub fn (r &Registry) snapshot() RegistrySnapshot {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	mut counter_names := r.counters.keys()
	counter_names.sort()
	mut counters := []CounterSnapshot{}
	for name in counter_names {
		counters << CounterSnapshot{
			name:  name
			value: r.counters[name] or { u64(0) }
		}
	}
	mut gauge_names := r.gauges.keys()
	gauge_names.sort()
	mut gauges := []GaugeSnapshot{}
	for name in gauge_names {
		gauges << GaugeSnapshot{
			name:  name
			value: r.gauges[name] or { i64(0) }
		}
	}
	mut hist_names := r.histograms.keys()
	hist_names.sort()
	mut histograms := []HistogramSnapshot{}
	for name in hist_names {
		h := r.histograms[name] or { new_histogram(name, []) }
		histograms << HistogramSnapshot{
			name:       name
			boundaries: h.boundaries.clone()
			buckets:    h.buckets.clone()
			count:      h.count
			sum:        h.sum
			mean:       h.mean()
			min:        h.min
			max:        h.max
			p50:        h.percentile(50)
			p95:        h.percentile(95)
			p99:        h.percentile(99)
		}
	}
	mut heat_names := r.heatmaps.keys()
	heat_names.sort()
	mut heatmaps := []HeatmapSnapshot{}
	for name in heat_names {
		h := r.heatmaps[name] or { new_heatmap(name, [], []) }
		heatmaps << HeatmapSnapshot{
			name:         name
			x_labels:     h.x_labels.clone()
			y_boundaries: h.y_boundaries.clone()
			cells:        clone_cells(h.cells)
			x_totals:     h.x_totals.clone()
			y_totals:     h.y_totals.clone()
			total:        h.total
		}
	}
	now := time.now()
	uptime := f64(now.unix_micro() - r.started_at.unix_micro()) / 1000000.0
	return RegistrySnapshot{
		started_at:     r.started_at
		uptime_seconds: uptime
		counters:       counters
		gauges:         gauges
		histograms:     histograms
		heatmaps:       heatmaps
	}
}

fn render_histogram_line(h HistogramSnapshot) string {
	return '${h.name} count=${h.count} sum=${types.format_float(h.sum)} mean=${types.format_float(h.mean)} min=${types.format_float(h.min)} max=${types.format_float(h.max)} p50=${types.format_float(h.p50)} p95=${types.format_float(h.p95)} p99=${types.format_float(h.p99)} buckets=${h.buckets}'
}

// Renders a snapshot as a deterministic human-readable report.
pub fn render_text(snap RegistrySnapshot) string {
	mut lines := []string{}
	lines << 'metrics since ${snap.started_at.format_rfc3339_micro()} uptime=${types.format_float(snap.uptime_seconds)}s'
	lines << 'counters:'
	if snap.counters.len == 0 {
		lines << '  (none)'
	}
	for c in snap.counters {
		lines << '  ${c.name}=${c.value}'
	}
	lines << 'gauges:'
	if snap.gauges.len == 0 {
		lines << '  (none)'
	}
	for g in snap.gauges {
		lines << '  ${g.name}=${g.value}'
	}
	lines << 'histograms:'
	if snap.histograms.len == 0 {
		lines << '  (none)'
	}
	for h in snap.histograms {
		lines << '  ${render_histogram_line(h)}'
	}
	lines << 'heatmaps:'
	if snap.heatmaps.len == 0 {
		lines << '  (none)'
	}
	for hm in snap.heatmaps {
		lines << '  ${hm.name} total=${hm.total}'
		for line in hm.to_heatmap().render_ascii().split('\n') {
			lines << '  ${line}'
		}
	}
	return lines.join('\n')
}

fn f64_array_json(values []f64) string {
	mut parts := []string{}
	for v in values {
		parts << types.format_float(v)
	}
	return '[${parts.join(',')}]'
}

fn u64_array_json(values []u64) string {
	mut parts := []string{}
	for v in values {
		parts << v.str()
	}
	return '[${parts.join(',')}]'
}

// Renders a snapshot as a single structured JSON object.
pub fn render_json(snap RegistrySnapshot) string {
	mut out := '{"started_at":"${snap.started_at.format_rfc3339_micro()}","uptime_seconds":${types.format_float(snap.uptime_seconds)},"counters":{'
	for i, c in snap.counters {
		if i > 0 {
			out += ','
		}
		out += '"${logging.escape_json_string(c.name)}":${c.value}'
	}
	out += '},"gauges":{'
	for i, g in snap.gauges {
		if i > 0 {
			out += ','
		}
		out += '"${logging.escape_json_string(g.name)}":${g.value}'
	}
	out += '},"histograms":['
	for i, h in snap.histograms {
		if i > 0 {
			out += ','
		}
		out += '{"name":"${logging.escape_json_string(h.name)}","count":${h.count},"sum":${types.format_float(h.sum)},"mean":${types.format_float(h.mean)},"min":${types.format_float(h.min)},"max":${types.format_float(h.max)},"p50":${types.format_float(h.p50)},"p95":${types.format_float(h.p95)},"p99":${types.format_float(h.p99)},"boundaries":${f64_array_json(h.boundaries)},"buckets":${u64_array_json(h.buckets)}}'
	}
	out += '],"heatmaps":['
	for i, hm in snap.heatmaps {
		if i > 0 {
			out += ','
		}
		mut labels := []string{}
		for label in hm.x_labels {
			labels << '"${logging.escape_json_string(label)}"'
		}
		mut cells := []string{}
		for row in hm.cells {
			cells << u64_array_json(row)
		}
		out += '{"name":"${logging.escape_json_string(hm.name)}","x_labels":[${labels.join(',')}],"y_boundaries":${f64_array_json(hm.y_boundaries)},"cells":[${cells.join(',')}],"total":${hm.total}}'
	}
	out += ']}'
	return out
}
