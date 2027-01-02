module entity

pub const device_status_pending = 'pending'
pub const device_status_approved = 'approved'
pub const device_status_consumed = 'consumed'

// DeviceAuth is one login request of a command line client. The user enters
// `user_code` in the browser while the client polls with the device code, of
// which only the SHA-256 hash is stored. Timestamps are Unix seconds.
pub struct DeviceAuth {
pub mut:
	id               int    @[primary; sql: serial]
	device_code_hash string @[unique; json: '-']
	user_code        string @[unique]
	status           string
	user_id          int
	expires_at       i64
	last_polled_at   i64
}
