module events

import sync
import time

// The kind of an engine event.
pub enum EventKind {
	server_started
	server_stopped
	connection_opened
	connection_closed
	protocol_mismatch
	auth_succeeded
	auth_failed
	auth_required
	transaction_begun
	transaction_committed
	transaction_rolled_back
	transaction_conflicted
	wal_compacted
	request_failed
}

// Returns the lowercase snake_case name of an event kind.
pub fn (k EventKind) str() string {
	mut name := ''
	match k {
		.server_started { name = 'server_started' }
		.server_stopped { name = 'server_stopped' }
		.connection_opened { name = 'connection_opened' }
		.connection_closed { name = 'connection_closed' }
		.protocol_mismatch { name = 'protocol_mismatch' }
		.auth_succeeded { name = 'auth_succeeded' }
		.auth_failed { name = 'auth_failed' }
		.auth_required { name = 'auth_required' }
		.transaction_begun { name = 'transaction_begun' }
		.transaction_committed { name = 'transaction_committed' }
		.transaction_rolled_back { name = 'transaction_rolled_back' }
		.transaction_conflicted { name = 'transaction_conflicted' }
		.wal_compacted { name = 'wal_compacted' }
		.request_failed { name = 'request_failed' }
	}
	return name
}

// One engine event with a human message and an optional numeric value.
pub struct Event {
pub:
	kind    EventKind
	message string
	value   i64
	ts      time.Time
}

// A subscriber receives every emitted event.
// Implementations may hold mutable state such as a logger or registry.
pub interface Subscriber {
mut:
	on_event(event Event)
}

// A thread-safe event dispatcher.
// It keeps a bounded history and per-kind counts, and forwards events to subscribers.
@[heap]
pub struct Dispatcher {
pub:
	history_cap int
pub mut:
	mu      &sync.Mutex
	subs    []Subscriber
	history []Event
	counts  map[EventKind]u64
	total   u64
}

// Creates an empty dispatcher with a bounded history size.
pub fn new_dispatcher(history_cap int) &Dispatcher {
	cap := if history_cap < 1 { 1 } else { history_cap }
	return &Dispatcher{
		history_cap: cap
		mu:          sync.new_mutex()
		subs:        []Subscriber{}
		history:     []Event{cap: cap}
		counts:      map[EventKind]u64{}
	}
}

// Registers a subscriber that receives all later events.
pub fn (mut d Dispatcher) subscribe(sub Subscriber) {
	d.mu.lock()
	d.subs << sub
	d.mu.unlock()
}

// Emits one event to history, counts, and every subscriber.
pub fn (mut d Dispatcher) emit(kind EventKind, message string, value i64) {
	event := Event{
		kind:    kind
		message: message
		value:   value
		ts:      time.now()
	}
	d.mu.lock()
	d.total++
	d.counts[kind] = (d.counts[kind] or { u64(0) }) + 1
	if d.history.len >= d.history_cap {
		d.history.delete(0)
	}
	d.history << event
	mut subs := []Subscriber{}
	for sub in d.subs {
		subs << sub
	}
	d.mu.unlock()
	for mut sub in subs {
		sub.on_event(event)
	}
}

// Returns how many events of a kind were emitted.
pub fn (d &Dispatcher) count(kind EventKind) u64 {
	d.mu.lock()
	defer {
		d.mu.unlock()
	}
	return d.counts[kind] or { u64(0) }
}

// Returns the total number of emitted events.
pub fn (d &Dispatcher) total_emitted() u64 {
	d.mu.lock()
	defer {
		d.mu.unlock()
	}
	return d.total
}

// Returns up to the most recent limit events in emission order.
pub fn (d &Dispatcher) recent(limit int) []Event {
	d.mu.lock()
	defer {
		d.mu.unlock()
	}
	mut out := []Event{}
	mut start := d.history.len - limit
	if start < 0 {
		start = 0
	}
	for i := start; i < d.history.len; i++ {
		out << d.history[i]
	}
	return out
}
