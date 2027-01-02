module repo

import db.pg
import entity { ApiToken }
import orm

pub struct ApiTokensRepo {
mut:
	db pg.DB @[required]
}

pub fn migrate_api_tokens(db orm.Connection) ! {
	sql db {
		create table ApiToken
	}!
}

pub fn api_tokens(db pg.DB) ApiTokensRepo {
	return ApiTokensRepo{
		db: db
	}
}

// create stores a new token, and deletes the tokens that have expired.
pub fn (r ApiTokensRepo) create(token ApiToken) ! {
	sql r.db {
		delete from ApiToken where expires_at <= token.created_at
		insert token into ApiToken
	}!
}

// find returns the unexpired token with this hash.
pub fn (r ApiTokensRepo) find(token_hash string, now i64) ?ApiToken {
	tokens := sql r.db {
		select from ApiToken where token_hash == token_hash && expires_at > now
	} or { return none }
	if tokens.len == 0 {
		return none
	}
	return tokens[0]
}

// revoke deletes the token with this hash.
pub fn (r ApiTokensRepo) revoke(token_hash string) ! {
	sql r.db {
		delete from ApiToken where token_hash == token_hash
	}!
}
