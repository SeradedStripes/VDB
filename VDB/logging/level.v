module logging

// Severity of a log record.
pub enum Level {
	trace
	debug
	info
	warn
	error
	fatal
}

pub fn level_from_string(s string) !Level {
	return match s.to_lower() {
		'trace' { Level.trace }
		'debug' { Level.debug }
		'info' { Level.info }
		'warn', 'warning' { Level.warn }
		'error', 'err' { Level.error }
		'fatal', 'crit', 'critical' { Level.fatal }
		else { error('unknown log level `${s}`') }
	}
}

pub fn (l Level) str() string {
	return match l {
		.trace { 'TRACE' }
		.debug { 'DEBUG' }
		.info { 'INFO' }
		.warn { 'WARN' }
		.error { 'ERROR' }
		.fatal { 'FATAL' }
	}
}

pub fn (l Level) rank() int {
	return match l {
		.trace { 0 }
		.debug { 1 }
		.info { 2 }
		.warn { 3 }
		.error { 4 }
		.fatal { 5 }
	}
}

pub fn (l Level) color() string {
	return match l {
		.trace { '\x1b[90m' }
		.debug { '\x1b[36m' }
		.info { '\x1b[32m' }
		.warn { '\x1b[33m' }
		.error { '\x1b[31m' }
		.fatal { '\x1b[1;31m' }
	}
}

pub fn (l Level) enabled(min Level) bool {
	return l.rank() >= min.rank()
}
