module diagnostics

import logging
import metrics
import time
import types
import vdb

// The VDB version reported by diagnostic snapshots.
pub const version = vdb.version

// A point-in-time diagnostic snapshot of a metrics registry.
pub struct Snapshot {
pub:
	version        string
	started_at     time.Time
	uptime_seconds f64
	metrics        metrics.RegistrySnapshot
}

// Collects a diagnostic snapshot from a metrics registry.
pub fn collect(registry &metrics.Registry) Snapshot {
	snap := registry.snapshot()
	return Snapshot{
		version:        version
		started_at:     snap.started_at
		uptime_seconds: snap.uptime_seconds
		metrics:        snap
	}
}

// Renders a diagnostic snapshot as a human-readable report.
pub fn render_text(snap Snapshot) string {
	mut out := 'vdb diagnostics version=${snap.version} uptime=${types.format_float(snap.uptime_seconds)}s\n'
	out += metrics.render_text(snap.metrics)
	return out
}

// Renders a diagnostic snapshot as a structured JSON object.
pub fn render_json(snap Snapshot) string {
	metrics_json := metrics.render_json(snap.metrics)
	inner := metrics_json[1..metrics_json.len - 1]
	return '{"version":"${logging.escape_json_string(snap.version)}",${inner}}'
}

// Collects and renders a diagnostic report in one call.
pub fn report_text(registry &metrics.Registry) string {
	return render_text(collect(registry))
}

// Collects and renders a diagnostic JSON report in one call.
pub fn report_json(registry &metrics.Registry) string {
	return render_json(collect(registry))
}
