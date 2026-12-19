module logging

import time

pub struct Logger {
pub:
	component string
	fmt       Format
	color     bool
pub mut:
	min_level Level
	sink      Sink
	fields    []Field
}

pub struct LoggerConfig {
pub:
	component string = 'vdb'
	min_level Level  = .info
	fmt       Format = .pretty
	color     bool
	sink      Sink = new_console_sink(.pretty, false)
	fields    []Field
}

pub fn new_logger(cfg LoggerConfig) Logger {
	return Logger{
		component: cfg.component
		min_level: cfg.min_level
		fmt:       cfg.fmt
		color:     cfg.color
		sink:      cfg.sink
		fields:    cfg.fields.clone()
	}
}

pub fn default_logger() Logger {
	return new_logger(LoggerConfig{})
}

pub fn new_null_logger(component string) Logger {
	return new_logger(LoggerConfig{
		component: component
		min_level: .fatal
		fmt:       .compact
		sink:      new_null_sink()
	})
}

pub fn (l Logger) child(component string) Logger {
	mut fields := l.fields.clone()
	return Logger{
		component: component
		min_level: l.min_level
		fmt:       l.fmt
		color:     l.color
		sink:      l.sink
		fields:    fields
	}
}

pub fn (l Logger) with_field(field Field) Logger {
	mut fields := l.fields.clone()
	fields << field
	return Logger{
		component: l.component
		min_level: l.min_level
		fmt:       l.fmt
		color:     l.color
		sink:      l.sink
		fields:    fields
	}
}

pub fn (l Logger) with_fields(fields []Field) Logger {
	mut all := l.fields.clone()
	for f in fields {
		all << f
	}
	return Logger{
		component: l.component
		min_level: l.min_level
		fmt:       l.fmt
		color:     l.color
		sink:      l.sink
		fields:    all
	}
}

pub fn (mut l Logger) set_level(level Level) {
	l.min_level = level
}

pub fn (l Logger) enabled(level Level) bool {
	return level.enabled(l.min_level)
}

pub fn (mut l Logger) log(level Level, message string, fields ...Field) {
	if !level.enabled(l.min_level) {
		return
	}
	mut all := l.fields.clone()
	for f in fields {
		all << f
	}
	record := Record{
		ts:        time.now()
		level:     level
		component: l.component
		message:   message
		fields:    all
	}
	l.sink.emit(record)
}

pub fn (mut l Logger) trace(message string, fields ...Field) {
	l.log(.trace, message, ...fields)
}

pub fn (mut l Logger) debug(message string, fields ...Field) {
	l.log(.debug, message, ...fields)
}

pub fn (mut l Logger) info(message string, fields ...Field) {
	l.log(.info, message, ...fields)
}

pub fn (mut l Logger) warn(message string, fields ...Field) {
	l.log(.warn, message, ...fields)
}

pub fn (mut l Logger) error(message string, fields ...Field) {
	l.log(.error, message, ...fields)
}

pub fn (mut l Logger) fatal(message string, fields ...Field) {
	l.log(.fatal, message, ...fields)
}

pub fn (mut l Logger) flush() {
	l.sink.flush()
}
