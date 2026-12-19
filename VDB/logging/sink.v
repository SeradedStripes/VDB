module logging

import os
import sync

pub interface Sink {
mut:
	emit(record Record)
	flush()
}

pub struct NullSink {}

pub fn new_null_sink() &NullSink {
	return &NullSink{}
}

pub fn (mut s NullSink) emit(_ Record) {}

pub fn (mut s NullSink) flush() {}

pub struct ConsoleSink {
mut:
	mu    &sync.Mutex
	fmt   Format
	color bool
}

pub fn new_console_sink(fmt Format, color bool) &ConsoleSink {
	return &ConsoleSink{
		mu:    sync.new_mutex()
		fmt:   fmt
		color: color
	}
}

pub fn (mut s ConsoleSink) emit(record Record) {
	line := record.format(s.fmt, s.color)
	s.mu.lock()
	eprintln(line)
	s.mu.unlock()
}

pub fn (mut s ConsoleSink) flush() {}

pub struct MemorySink {
mut:
	mu       &sync.Mutex
	capacity int
	records  []Record
}

pub fn new_memory_sink(capacity int) &MemorySink {
	cap := if capacity < 1 { 1 } else { capacity }
	return &MemorySink{
		mu:       sync.new_mutex()
		capacity: cap
		records:  []Record{cap: cap}
	}
}

pub fn (mut s MemorySink) emit(record Record) {
	s.mu.lock()
	if s.records.len >= s.capacity {
		s.records.delete(0)
	}
	s.records << record
	s.mu.unlock()
}

pub fn (mut s MemorySink) flush() {}

pub fn (mut s MemorySink) snapshot() []Record {
	s.mu.lock()
	out := s.records.clone()
	s.mu.unlock()
	return out
}

pub fn (mut s MemorySink) len() int {
	s.mu.lock()
	n := s.records.len
	s.mu.unlock()
	return n
}

pub struct FileSink {
mut:
	mu   &sync.Mutex
	path string
	fmt  Format
}

pub fn new_file_sink(path string, fmt Format) !&FileSink {
	if path.len == 0 {
		return error('log file path must not be empty')
	}
	// ensure file exists
	mut f := os.open_append(path) or { return err }
	f.close()
	return &FileSink{
		mu:   sync.new_mutex()
		path: path
		fmt:  fmt
	}
}

pub fn (mut s FileSink) emit(record Record) {
	line := record.format(s.fmt, false) + '\n'
	s.mu.lock()
	mut f := os.open_append(s.path) or {
		s.mu.unlock()
		return
	}
	f.write_string(line) or {}
	f.close()
	s.mu.unlock()
}

pub fn (mut s FileSink) flush() {}

pub struct MultiSink {
mut:
	sinks []Sink
}

pub fn new_multi_sink(sinks []Sink) &MultiSink {
	return &MultiSink{ sinks: sinks }
}

pub fn (mut s MultiSink) emit(record Record) {
	for mut sink in s.sinks {
		sink.emit(record)
	}
}

pub fn (mut s MultiSink) flush() {
	for mut sink in s.sinks {
		sink.flush()
	}
}
