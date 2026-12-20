module zero_downtime

import config
import logging
import maintenance
import networking

// What a hot reload changed.
pub struct ReloadPlan {
pub:
	listen_changed     bool
	credential_changed bool
	policy_changed     bool
	data_dir_changed   bool
}

// What a hot reload applied.
pub struct ReloadSummary {
pub:
	listen_changed     bool
	credential_changed bool
	policy_changed     bool
	old_addr           string
	new_addr           string
}

fn same_credential(a config.Config, b config.Config) bool {
	return a.password == b.password && a.password_hash == b.password_hash
}

// Computes what a reload from old_cfg to new_cfg would change.
pub fn plan(old_cfg config.Config, new_cfg config.Config) ReloadPlan {
	return ReloadPlan{
		listen_changed:     old_cfg.listen_addr != new_cfg.listen_addr
		credential_changed: !same_credential(old_cfg, new_cfg)
		policy_changed:     old_cfg.max_wal_records != new_cfg.max_wal_records
			|| old_cfg.max_wal_bytes != new_cfg.max_wal_bytes
		data_dir_changed:   old_cfg.data_dir != new_cfg.data_dir
	}
}

// Applies a new configuration to a running server without dropping connections.
// Changing data_dir at runtime is rejected.
// The listen address change rebinds the listener, and a failed bind keeps the old listener serving.
// Credential and compaction policy changes apply immediately, with credentials affecting new connections only.
pub fn apply(mut server networking.Server, old_cfg config.Config, new_cfg config.Config, mut logger logging.Logger) !ReloadSummary {
	reload := plan(old_cfg, new_cfg)
	if reload.data_dir_changed {
		return error('data_dir cannot change at runtime')
	}
	if reload.listen_changed {
		server.restart_listener(new_cfg.listen_addr)!
		logger.info('listener restarted', logging.str_field('addr', new_cfg.listen_addr))
	}
	if reload.credential_changed {
		server.password = new_cfg.password
		server.password_hash = new_cfg.password_hash
		logger.info('credentials updated for new connections')
	}
	if reload.policy_changed {
		server.policy = maintenance.CheckpointPolicy{
			max_wal_records: new_cfg.max_wal_records
			max_wal_bytes:   new_cfg.max_wal_bytes
		}
		logger.info('compaction policy updated')
	}
	return ReloadSummary{
		listen_changed:     reload.listen_changed
		credential_changed: reload.credential_changed
		policy_changed:     reload.policy_changed
		old_addr:           old_cfg.listen_addr
		new_addr:           new_cfg.listen_addr
	}
}
