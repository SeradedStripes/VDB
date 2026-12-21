module replication

import backup
import lifecycle
import net
import networking
import os
import protocol
import sync.stdatomic
import time
import vdb

// Follower state for pulling the leader WAL into a local session.
// The stop flag is shared with the owner so the loop can be halted at shutdown.
pub struct Follower {
pub:
	leader_addr string
	password    string
	stop_flag   &stdatomic.AtomicVal[int] = unsafe { nil }
pub mut:
	resume_offset   int
	applied_records u64
	resynced        bool
}

// A minimal framed protocol client to the leader.
struct Client {
mut:
	conn    &net.TcpConn
	decoder protocol.FrameDecoder
	buf     []u8
}

fn new_client(addr string, password string) !Client {
	mut conn := net.dial_tcp(addr)!
	conn.set_read_timeout(10 * time.second)
	mut client := Client{
		conn:    conn
		decoder: protocol.FrameDecoder{
			buf: []u8{}
		}
		buf:     []u8{len: 65536}
	}
	auth := client.request('AUTH ${password}')!
	if !auth.ok {
		client.close()
		return error('replication authentication failed: ${auth.error_message}')
	}
	return client
}

fn (mut c Client) request(payload string) !protocol.DecodedResponse {
	c.conn.write(protocol.encode_frame(payload))!
	for {
		n := c.conn.read(mut c.buf)!
		if n == 0 {
			return error('leader closed the connection')
		}
		payloads := c.decoder.feed(c.buf[..n])!
		if payloads.len > 0 {
			return protocol.decode_response(payloads[0])!
		}
	}
}

fn (mut c Client) close() {
	c.conn.close() or {}
}

// Fetches the full leader snapshot and restores it into the session.
// Returns the leader WAL offset the snapshot corresponds to.
// The leader checkpoints before serving the first snapshot chunk.
pub fn sync_snapshot(mut session lifecycle.Session, follower &Follower) !int {
	mut client := new_client(follower.leader_addr, follower.password)!
	defer {
		client.close()
	}
	// The snapshot is fetched first because the first chunk checkpoints the leader.
	// The resume offset is queried afterwards so it reflects the checkpointed snapshot.
	// A concurrent checkpoint between the two could still invalidate the offsets, which is why reconnect always resynchronizes.
	mut snapshot := []u8{}
	mut total := 1
	mut chunk_idx := 0
	for chunk_idx < total {
		resp := client.request('${vdb.repl_snapshot_cmd} ${chunk_idx}')!
		if !resp.ok {
			return error(resp.error_message)
		}
		if resp.queries.len == 0 || resp.queries[0].rows.len == 0 {
			return error('leader returned no snapshot chunk')
		}
		row := resp.queries[0].rows[0]
		total = int(row[1].int_value)
		snapshot << row[2].string_value.bytes()
		chunk_idx++
	}
	info := client.request(vdb.repl_info_cmd)!
	if !info.ok {
		return error(info.error_message)
	}
	if info.queries.len == 0 || info.queries[0].rows.len == 0 {
		return error('leader returned no replication info')
	}
	resume := int(info.queries[0].rows[0][2].int_value)
	artifact := os.join_path(session.dir, 'replication-snapshot.vdbbak')
	backup.create_from_snapshot(snapshot, resume, artifact)!
	lifecycle.restore(mut session, artifact)!
	os.rm(artifact) or {}
	return resume
}

// Pulls and applies leader WAL records starting at the offset.
// Returns the new offset and the number of applied records.
pub fn pull_records(mut session lifecycle.Session, follower &Follower, from int, max_records int) !(int, int) {
	mut client := new_client(follower.leader_addr, follower.password)!
	defer {
		client.close()
	}
	resp := client.request('${vdb.repl_records_cmd} ${from} ${max_records}')!
	if !resp.ok {
		return error(resp.error_message)
	}
	if resp.queries.len < 2 || resp.queries[0].rows.len == 0 {
		return error('leader returned no records info')
	}
	end := int(resp.queries[0].rows[0][1].int_value)
	mut statements := []string{}
	for row in resp.queries[1].rows {
		statements << row[0].string_value
	}
	if statements.len > 0 {
		lifecycle.apply_replicated(mut session, statements)!
	}
	return end, statements.len
}

// Runs the follower loop against a server session until the stop flag is set.
// A reconnect always resynchronizes the snapshot because leader WAL offsets change after compaction.
// Errors back off briefly instead of terminating the loop.
pub fn run(mut server networking.Server, mut follower &Follower, done chan bool) {
	for follower.stop_flag.load() == 0 {
		if !follower.resynced {
			follower.resume_offset = sync_snapshot(mut server.session, follower) or {
				time.sleep(500 * time.millisecond)
				continue
			}
			follower.resynced = true
		}
		end, count := pull_records(mut server.session, follower, follower.resume_offset, 200) or {
			follower.resynced = false
			time.sleep(500 * time.millisecond)
			continue
		}
		follower.resume_offset = end
		follower.applied_records += u64(count)
		if count == 0 {
			time.sleep(100 * time.millisecond)
		}
	}
	done <- true
}
