module events

import logging
import metrics

struct Collector {
mut:
	collected []EventKind
}

fn (mut c Collector) on_event(event Event) {
	c.collected << event.kind
}

fn test_counts_and_history() {
	mut d := new_dispatcher(3)
	d.emit(.auth_failed, 'first', 0)
	d.emit(.auth_failed, 'second', 0)
	d.emit(.wal_compacted, 'third', 7)
	d.emit(.connection_opened, 'fourth', 0)
	assert d.count(.auth_failed) == 2
	assert d.count(.wal_compacted) == 1
	assert d.count(.server_started) == 0
	assert d.total_emitted() == 4
	recent := d.recent(10)
	assert recent.len == 3
	assert recent[0].message == 'second'
	assert recent[2].kind == .connection_opened
	last_two := d.recent(2)
	assert last_two.len == 2
	assert last_two[1].message == 'fourth'
	assert d.recent(0).len == 0
}

fn test_subscribers_receive_events() {
	mut d := new_dispatcher(10)
	mut first := &Collector{}
	mut second := &Collector{}
	d.subscribe(Subscriber(first))
	d.subscribe(Subscriber(second))
	d.emit(.transaction_committed, 'tx', 1)
	d.emit(.transaction_rolled_back, 'tx', 2)
	assert first.collected == [EventKind.transaction_committed, EventKind.transaction_rolled_back]
	assert second.collected.len == 2
}

fn emit_worker(d &Dispatcher, done chan bool) {
	for i := 0; i < 100; i++ {
		d.emit(.request_failed, 'concurrent', 0)
	}
	done <- true
}

fn test_concurrent_emits_are_counted() {
	mut d := new_dispatcher(50)
	done := chan bool{cap: 8}
	for w := 0; w < 8; w++ {
		go emit_worker(d, done)
	}
	for r := 0; r < 8; r++ {
		_ = <-done
	}
	assert d.count(.request_failed) == 800
	assert d.total_emitted() == 800
	assert d.recent(1000).len == 50
}

fn test_log_subscriber() {
	mut sink := logging.new_memory_sink(10)
	mut logger := logging.new_logger(logging.LoggerConfig{
		component: 'events'
		min_level: .debug
		fmt:       .compact
		sink:      sink
	})
	mut sub := new_log_subscriber(logger)
	sub.on_event(Event{
		kind:    .auth_failed
		message: 'bad password'
	})
	sub.on_event(Event{
		kind:    .connection_opened
		message: 'client'
	})
	records := sink.snapshot()
	assert records.len == 2
	assert records[0].level == .warn
	assert records[1].level == .debug
}

fn test_metrics_subscriber() {
	mut registry := metrics.new_registry()
	mut sub := new_metrics_subscriber(registry)
	sub.on_event(Event{
		kind: .transaction_committed
	})
	sub.on_event(Event{
		kind: .transaction_committed
	})
	sub.on_event(Event{
		kind: .wal_compacted
	})
	assert registry.counter('events_transaction_committed_total') == 2
	assert registry.counter('events_wal_compacted_total') == 1
}
