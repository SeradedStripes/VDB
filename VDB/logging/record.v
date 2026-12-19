module logging

import time

pub enum Format {
	pretty
	compact
	json
}

pub struct Record {
pub:
	ts        time.Time
	level     Level
	component string
	message   string
	fields    []Field
}

pub fn (r Record) format(fmt Format, color bool) string {
	return match fmt {
		.pretty { r.format_pretty(color) }
		.compact { r.format_compact() }
		.json { r.format_json() }
	}
}

fn (r Record) format_pretty(color bool) string {
	ts := r.ts.format_ss_micro()
	level := if color { '${r.level.color()}${r.level.str()}\x1b[0m' } else { r.level.str() }
	mut out := '${ts} ${pad_right(level, if color { 14 } else { 5 })} [${r.component}] ${r.message}'
	if r.fields.len > 0 {
		out += ' '
		for i, f in r.fields {
			if i > 0 {
				out += ' '
			}
			out += '${f.key}=${quote_value(f.value_string())}'
		}
	}
	return out
}

fn (r Record) format_compact() string {
	mut out := '${r.ts.unix_milli()} ${r.level.str()} ${r.component} ${r.message}'
	for f in r.fields {
		out += ' ${f.key}=${quote_value(f.value_string())}'
	}
	return out
}

fn (r Record) format_json() string {
	mut out := '{"ts":"${r.ts.format_rfc3339_micro()}","level":"${r.level.str()}","component":"${escape_json_string(r.component)}","message":"${escape_json_string(r.message)}"'
	if r.fields.len > 0 {
		out += ',"fields":{'
		for i, f in r.fields {
			if i > 0 {
				out += ','
			}
			out += f.json_fragment()
		}
		out += '}'
	}
	out += '}'
	return out
}

fn pad_right(s string, width int) string {
	if s.len >= width {
		return s
	}
	return s + ' '.repeat(width - s.len)
}

fn quote_value(s string) string {
	if s.len == 0 {
		return '""'
	}
	mut needs := false
	for c in s.bytes() {
		if c == ` ` || c == `\t` || c == `\n` || c == `"` || c == `=` {
			needs = true
			break
		}
	}
	if !needs {
		return s
	}
	return '"${escape_json_string(s)}"'
}
