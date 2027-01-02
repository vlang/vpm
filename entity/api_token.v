module entity

pub const api_token_scope_publish = 'publish'

// ApiToken is a site token of a command line client. Only the SHA-256 hash of
// the token is stored. Timestamps are Unix seconds.
pub struct ApiToken {
pub mut:
	id         int @[primary; sql: serial]
	user_id    int
	token_hash string @[unique; json: '-']
	created_at i64
	expires_at i64
	// Comma-separated scopes.
	scopes string
}

// has_scope reports whether the token was issued with `scope`.
pub fn (tok ApiToken) has_scope(scope string) bool {
	return scope in tok.scopes.split(',')
}
