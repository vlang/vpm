module entity

pub const device_status_pending = 'pending'
pub const device_status_approved = 'approved'
pub const device_status_consumed = 'consumed'
pub const device_status_denied = 'denied'

// DeviceAuth tracks one terminal device authorization request. pending_token
// holds the plaintext site token only between approval and the single successful
// poll that consumes it.
pub struct DeviceAuth {
pub mut:
	id               int    @[primary; sql: serial]
	device_code_hash string @[unique; json: '-']
	user_code        string @[unique]
	status           string
	user_id          int
	pending_token    string @[json: '-']
	created_at       i64
	expires_at       i64
	last_polled_at   i64
	interval_secs    int
}

// CliAuth tracks one loopback PKCE authorization attempt from the V CLI.
// site_state_hash identifies the opaque state sent to GitHub so it never
// appears in the database in plaintext.
pub struct CliAuth {
pub mut:
	id               int    @[primary; sql: serial]
	site_state_hash  string @[unique; json: '-']
	redirect_uri     string
	code_challenge   string @[json: '-']
	client_state     string @[json: '-']
	created_at       i64
	expires_at       i64
	callback_seen_at i64
	consumed_at      i64
}
