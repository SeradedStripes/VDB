module vdb

fn test_version_shape() {
	assert version.len > 0
	assert version.split('.').len == 3
}

fn test_password_bounds_are_ordered() {
	assert password_min_len > 0
	assert password_max_len >= password_min_len
}

fn test_durable_filenames_are_distinct() {
	assert snapshot_filename.len > 0
	assert snapshot_tmp_filename.len > 0
	assert wal_filename.len > 0
	assert snapshot_filename != wal_filename
	assert snapshot_tmp_filename != snapshot_filename
}
