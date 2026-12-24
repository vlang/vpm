module entity

// ApiToken stores only a SHA-256 hash of an opaque site token. The plaintext
// token is handed to the client once at issuance and never persisted.
// Timestamps are Unix seconds so expiry and revocation checks are exact and
// independent of timezone formatting.
pub struct ApiToken {
pub mut:
	id           int @[primary; sql: serial]
	user_id      int
	token_hash   string @[unique; json: '-']
	created_at   i64
	expires_at   i64
	last_used_at i64
	revoked_at   i64
}

pub fn (tok ApiToken) is_usable(now i64) bool {
	return tok.revoked_at == 0 && tok.expires_at > now
}
