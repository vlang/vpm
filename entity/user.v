module entity

import time

@[json: 'user']
pub struct User {
pub mut:
	id         int @[primary; sql: serial]
	github_id  int
	username   string @[unique]
	avatar_url string

	is_blocked   bool
	block_reason string
	is_admin     bool

	// Session credential used for cookie authentication. It must never be
	// included in serialized User values.
	random_id string @[json: '-']

	// GitHub OAuth token used for repository permission checks during package operations.
	// Stored encrypted with an `enc:v1:` prefix; never included in serialized User values.
	github_token string @[json: '-']

	// Refresh token issued when the OAuth app requests offline_access.
	// Stored encrypted with an `enc:v1:` prefix; empty on GitHub Enterprise Server
	// or for PATs.
	github_refresh_token string @[json: '-']

	// Unix seconds at which github_token expires, or 0 for non-expiring/PAT tokens.
	github_token_expires_at i64 @[json: '-']

	created_at time.Time = time.now()
	updated_at time.Time = time.now()
}
