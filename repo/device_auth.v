module repo

import db.pg
import entity { DeviceAuth }
import orm

pub struct DeviceAuthsRepo {
mut:
	db pg.DB @[required]
}

pub fn migrate_device_auths(db orm.Connection) ! {
	sql db {
		create table DeviceAuth
	}!
}

pub fn device_auths(db pg.DB) DeviceAuthsRepo {
	return DeviceAuthsRepo{
		db: db
	}
}

// create stores a new pending request, and deletes the requests that have expired.
pub fn (r DeviceAuthsRepo) create(device_code_hash string, user_code string, now i64, expires_at i64) ! {
	request := DeviceAuth{
		device_code_hash: device_code_hash
		user_code:        user_code
		status:           entity.device_status_pending
		expires_at:       expires_at
	}
	sql r.db {
		delete from DeviceAuth where expires_at <= now
		insert request into DeviceAuth
	}!
}

// find returns the request with this device code hash.
pub fn (r DeviceAuthsRepo) find(device_code_hash string) ?DeviceAuth {
	requests := sql r.db {
		select from DeviceAuth where device_code_hash == device_code_hash
	} or { return none }
	if requests.len == 0 {
		return none
	}
	return requests[0]
}

// record_poll stores the time of the client's last poll.
pub fn (r DeviceAuthsRepo) record_poll(id int, now i64) ! {
	sql r.db {
		update DeviceAuth set last_polled_at = now where id == id
	}!
}

// approve binds a pending, unexpired request to a user. It returns false if there is none.
pub fn (mut r DeviceAuthsRepo) approve(user_code string, user_id int, now i64) !bool {
	rows := r.db.exec_param_many("UPDATE deviceauth SET status = 'approved', user_id = $1
		 WHERE user_code = $2 AND status = 'pending' AND expires_at > $3 RETURNING id", [
		user_id.str(),
		user_code,
		now.str(),
	])!
	return rows.len > 0
}

// consume marks an approved, unexpired request as used and returns its user id.
// It returns 0 if there is none, so each request yields a user only once.
pub fn (mut r DeviceAuthsRepo) consume(device_code_hash string, now i64) !int {
	rows := r.db.exec_param_many("UPDATE deviceauth SET status = 'consumed'
		 WHERE device_code_hash = $1 AND status = 'approved' AND expires_at > $2 RETURNING user_id", [
		device_code_hash,
		now.str(),
	])!
	if rows.len == 0 {
		return 0
	}
	return rows[0].val(0).int()
}
