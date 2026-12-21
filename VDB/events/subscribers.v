module events

import logging
import metrics

// Forwards events to a logger, choosing a level per event kind.
pub struct LogSubscriber {
mut:
	logger logging.Logger
}

// Creates a subscriber writing events through the given logger.
pub fn new_log_subscriber(logger logging.Logger) &LogSubscriber {
	return &LogSubscriber{
		logger: logger
	}
}

// Records an event at a kind-appropriate log level.
pub fn (mut s LogSubscriber) on_event(event Event) {
	mut fields := []logging.Field{}
	fields << logging.str_field('event', event.kind.str())
	if event.message.len > 0 {
		fields << logging.str_field('detail', event.message)
	}
	if event.value != 0 {
		fields << logging.i64_field('value', event.value)
	}
	match event.kind {
		.auth_failed, .auth_required, .protocol_mismatch, .request_failed, .transaction_conflicted {
			s.logger.warn('engine event', ...fields)
		}
		.connection_opened, .connection_closed {
			s.logger.debug('engine event', ...fields)
		}
		else {
			s.logger.info('engine event', ...fields)
		}
	}
}

// Forwards events into a metrics registry as per-kind counters.
pub struct MetricsSubscriber {
mut:
	registry &metrics.Registry
}

// Creates a subscriber incrementing `events_<kind>_total` counters.
pub fn new_metrics_subscriber(registry &metrics.Registry) &MetricsSubscriber {
	return &MetricsSubscriber{
		registry: registry
	}
}

// Increments the counter for the event kind.
pub fn (mut s MetricsSubscriber) on_event(event Event) {
	s.registry.inc_counter('events_${event.kind.str()}_total', 1)
}
