module logging

import os
import time

fn test_level_parse_and_rank() {
	assert level_from_string('INFO')! == .info
	assert level_from_string('warning')! == .warn
	assert level_from_string('err')! == .error
	assert Level.debug.rank() < Level.info.rank()
	assert Level.error.enabled(.warn)
	assert !Level.info.enabled(.error)
}

fn test_field_json_and_value() {
	f := str_field('name', 'a"b')
	assert f.value_string() == 'a"b'
	assert f.json_fragment().contains('"name":"a\\"b"')
	n := int_field('n', 7)
	assert n.json_fragment() == '"n":7'
}

fn test_record_formats() {
	r := Record{
		ts:        time.unix(0)
		level:     .info
		component: 'test'
		message:   'hello'
		fields:    [str_field('k', 'v'), int_field('n', 1)]
	}
	pretty := r.format(.pretty, false)
	assert pretty.contains('[test] hello')
	assert pretty.contains('k=v')
	assert pretty.contains('n=1')
	json := r.format(.json, false)
	assert json.contains('"component":"test"')
	assert json.contains('"message":"hello"')
	assert json.contains('"fields"')
	compact := r.format(.compact, false)
	assert compact.contains('INFO test hello')
}

fn test_memory_sink_ring() {
	mut sink := new_memory_sink(2)
	sink.emit(Record{ ts: time.unix(0), level: .info, component: 'c', message: 'a' })
	sink.emit(Record{ ts: time.unix(0), level: .info, component: 'c', message: 'b' })
	sink.emit(Record{ ts: time.unix(0), level: .info, component: 'c', message: 'c' })
	records := sink.snapshot()
	assert records.len == 2
	assert records[0].message == 'b'
	assert records[1].message == 'c'
}

fn test_logger_filters_and_binds_fields() {
	mut sink := new_memory_sink(10)
	mut log := new_logger(LoggerConfig{
		component: 'server'
		min_level: .info
		fmt:       .json
		sink:      sink
		fields:    [str_field('service', 'vdb')]
	})
	log.debug('hidden')
	log.info('visible', int_field('port', 7680))
	records := sink.snapshot()
	assert records.len == 1
	assert records[0].message == 'visible'
	assert records[0].fields.len == 2
	assert records[0].fields[0].key == 'service'
	assert records[0].fields[1].key == 'port'
}

fn test_child_logger() {
	mut sink := new_memory_sink(10)
	mut base := new_logger(LoggerConfig{ component: 'vdb', min_level: .debug, fmt: .json, sink: sink })
	mut child := base.child('net')
	child.warn('oops', str_field('addr', '127.0.0.1'))
	records := sink.snapshot()
	assert records.len == 1
	assert records[0].component == 'net'
	assert records[0].level == .warn
}

fn test_file_sink_writes() {
	path := os.join_path(os.temp_dir(), 'vdb_logging_test.log')
	os.rm(path) or {}
	mut sink := new_file_sink(path, .json) or { panic(err.msg()) }
	sink.emit(Record{ ts: time.unix(0), level: .error, component: 'c', message: 'boom' })
	sink.flush()
	content := os.read_file(path) or { panic(err.msg()) }
	assert content.contains('"message":"boom"')
	os.rm(path) or {}
}

fn test_multi_sink() {
	mut a := new_memory_sink(10)
	mut b := new_memory_sink(10)
	mut sink := new_multi_sink([Sink(a), Sink(b)])
	sink.emit(Record{ ts: time.unix(0), level: .info, component: 'c', message: 'x' })
	assert a.len() == 1
	assert b.len() == 1
}

fn test_null_logger() {
	mut log := new_logger(LoggerConfig{ component: 'noop', min_level: .trace, fmt: .compact, sink: new_null_sink() })
	log.info('nothing', str_field('k', 'v'))
	log.flush()
}
