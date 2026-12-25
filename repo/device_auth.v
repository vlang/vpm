module repo

import db.pg
import entity { CliAuth, DeviceAuth }
import orm

pub struct DeviceAuthsRepo {
mut:
	db pg.DB @[required]
}

pub fn migrate_device_auths(db orm.Connection) ! {
	sql db {
		create table DeviceAuth
	}!
	mut db_mut := db
	db_mut.execute('CREATE INDEX IF NOT EXISTS idx_deviceauth_status ON deviceauth (status)')!
}

pub fn device_auths(db pg.DB) DeviceAuthsRepo {
	return DeviceAuthsRepo{
		db: db
	}
}

const device_auth_columns = 'id, device_code_hash, user_code, status, user_id, pending_token, created_at, expires_at, last_polled_at, interval_secs'

pub fn (mut r DeviceAuthsRepo) create(rec DeviceAuth) ! {
	r.db.exec_param_many("INSERT INTO deviceauth (device_code_hash, user_code, status, user_id, pending_token,
		 created_at, expires_at, last_polled_at, interval_secs)
		 VALUES ($1, $2, $3, 0, '', $4, $5, 0, $6)",
		[
			rec.device_code_hash,
			rec.user_code,
			rec.status,
			rec.created_at.str(),
			rec.expires_at.str(),
			rec.interval_secs.str(),
		])!
}

pub fn (mut r DeviceAuthsRepo) find_by_code_hash(device_code_hash string) ?DeviceAuth {
	rows := r.db.exec_param_many('SELECT ${device_auth_columns} FROM deviceauth WHERE device_code_hash = $1',
		[device_code_hash]) or { return none }
	if rows.len == 0 {
		return none
	}
	return device_auth_from_row(rows[0])
}

pub fn (mut r DeviceAuthsRepo) find_by_user_code(user_code string) ?DeviceAuth {
	rows := r.db.exec_param_many('SELECT ${device_auth_columns} FROM deviceauth WHERE user_code = $1',
		[user_code]) or { return none }
	if rows.len == 0 {
		return none
	}
	return device_auth_from_row(rows[0])
}

pub fn (mut r DeviceAuthsRepo) record_poll(id int, now i64) ! {
	r.db.exec_param_many('UPDATE deviceauth SET last_polled_at = $1 WHERE id = $2', [
		now.str(),
		id.str(),
	])!
}

// approve binds an unexpired pending device code to a user and stores the
// single-use site token. The conditional update prevents a second approval.
pub fn (mut r DeviceAuthsRepo) approve(user_code string, user_id int, pending_token string, now i64) !bool {
	rows := r.db.exec_param_many('UPDATE deviceauth SET status = \'${entity.device_status_approved}\', user_id = $1,
		 pending_token = $2
		 WHERE user_code = $3 AND status = \'pending\' AND expires_at > $4
		 RETURNING id',
		[user_id.str(), pending_token, user_code, now.str()])!
	return rows.len > 0
}

// consume_approved atomically marks an approved device auth as consumed and
// returns the plaintext site token exactly once.
pub fn (mut r DeviceAuthsRepo) consume_approved(device_code_hash string) ?string {
	rows := r.db.exec_param_many('UPDATE deviceauth SET status = \'consumed\', pending_token = \'\'
		 WHERE device_code_hash = $1 AND status = \'${entity.device_status_approved}\'
		 RETURNING pending_token',
		[device_code_hash]) or { return none }
	if rows.len == 0 || rows[0].val(0) == '' {
		return none
	}
	return rows[0].val(0)
}

fn device_auth_from_row(row pg.Row) DeviceAuth {
	return DeviceAuth{
		id:               row.val(0).int()
		device_code_hash: row.val(1)
		user_code:        row.val(2)
		status:           row.val(3)
		user_id:          row.val(4).int()
		pending_token:    row.val(5)
		created_at:       row.val(6).i64()
		expires_at:       row.val(7).i64()
		last_polled_at:   row.val(8).i64()
		interval_secs:    row.val(9).int()
	}
}

pub struct CliAuthsRepo {
mut:
	db pg.DB @[required]
}

pub fn migrate_cli_auths(db orm.Connection) ! {
	sql db {
		create table CliAuth
	}!
	mut db_mut := db
	db_mut.execute('CREATE INDEX IF NOT EXISTS idx_cliauth_callback ON cliauth (callback_seen_at, consumed_at)')!
}

pub fn cli_auths(db pg.DB) CliAuthsRepo {
	return CliAuthsRepo{
		db: db
	}
}

const cli_auth_columns = 'id, site_state_hash, redirect_uri, code_challenge, client_state, created_at, expires_at, callback_seen_at, consumed_at'

pub fn (mut r CliAuthsRepo) create(rec CliAuth) ! {
	r.db.exec_param_many('INSERT INTO cliauth (site_state_hash, redirect_uri, code_challenge, client_state,
		 created_at, expires_at, callback_seen_at, consumed_at)
		 VALUES ($1, $2, $3, $4, $5, $6, 0, 0)',
		[
			rec.site_state_hash,
			rec.redirect_uri,
			rec.code_challenge,
			rec.client_state,
			rec.created_at.str(),
			rec.expires_at.str(),
		])!
}

// mark_callback_seen validates the GitHub state and records that GitHub
// redirected back, atomically preventing a second callback for the same state.
pub fn (mut r CliAuthsRepo) mark_callback_seen(site_state_hash string, now i64) ?CliAuth {
	rows := r.db.exec_param_many('UPDATE cliauth SET callback_seen_at = $1
		 WHERE site_state_hash = $2 AND callback_seen_at = 0 AND consumed_at = 0 AND expires_at > $3
		 RETURNING ${cli_auth_columns}',
		[now.str(), site_state_hash, now.str()]) or { return none }
	if rows.len == 0 {
		return none
	}
	return cli_auth_from_row(rows[0])
}

pub fn (mut r CliAuthsRepo) find_pending_for_token(redirect_uri string, now i64) []CliAuth {
	rows := r.db.exec_param_many('SELECT ${cli_auth_columns} FROM cliauth
		 WHERE redirect_uri = $1 AND callback_seen_at > 0 AND consumed_at = 0 AND expires_at > $2
		 ORDER BY id DESC LIMIT 16',
		[redirect_uri, now.str()]) or { return [] }
	mut res := []CliAuth{cap: rows.len}
	for row in rows {
		res << cli_auth_from_row(row)
	}
	return res
}

pub fn (mut r CliAuthsRepo) consume(id int, now i64) !bool {
	rows := r.db.exec_param_many('UPDATE cliauth SET consumed_at = $1
		 WHERE id = $2 AND consumed_at = 0 AND callback_seen_at > 0 AND expires_at > $3
		 RETURNING id',
		[now.str(), id.str(), now.str()])!
	return rows.len > 0
}

fn cli_auth_from_row(row pg.Row) CliAuth {
	return CliAuth{
		id:               row.val(0).int()
		site_state_hash:  row.val(1)
		redirect_uri:     row.val(2)
		code_challenge:   row.val(3)
		client_state:     row.val(4)
		created_at:       row.val(5).i64()
		expires_at:       row.val(6).i64()
		callback_seen_at: row.val(7).i64()
		consumed_at:      row.val(8).i64()
	}
}
