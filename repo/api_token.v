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
	mut db_mut := db
	db_mut.execute("ALTER TABLE apitoken ADD COLUMN IF NOT EXISTS scopes TEXT NOT NULL DEFAULT 'publish'")!
	db_mut.execute('CREATE INDEX IF NOT EXISTS idx_apitoken_user_id ON apitoken (user_id)')!
}

pub fn api_tokens(db pg.DB) ApiTokensRepo {
	return ApiTokensRepo{
		db: db
	}
}

const api_token_columns = 'id, user_id, token_hash, created_at, expires_at, last_used_at, revoked_at, scopes'

// issue stores only the hash of the plaintext token and returns the stored row.
// Site tokens default to the 'publish' scope.
pub fn (mut r ApiTokensRepo) issue(user_id int, token_hash string, created_at i64, expires_at i64, scopes ...string) !ApiToken {
	effective_scopes := if scopes.len > 0 && scopes[0] != '' {
		scopes[0]
	} else {
		entity.api_token_scope_publish
	}
	rows := r.db.exec_param_many('INSERT INTO apitoken (user_id, token_hash, created_at, expires_at, last_used_at, revoked_at, scopes)
		 VALUES ($1, $2, $3, $4, 0, 0, $5)
		 RETURNING ${api_token_columns}',
		[user_id.str(), token_hash, created_at.str(), expires_at.str(), effective_scopes])!
	if rows.len == 0 {
		return error('failed to issue api token')
	}
	return api_token_from_row(rows[0])
}

pub fn (mut r ApiTokensRepo) find_active_by_hash(token_hash string, now i64) ?ApiToken {
	rows := r.db.exec_param_many('SELECT ${api_token_columns} FROM apitoken
		 WHERE token_hash = $1 AND revoked_at = 0 AND expires_at > $2',
		[token_hash, now.str()]) or { return none }
	if rows.len == 0 {
		return none
	}
	return api_token_from_row(rows[0])
}

pub fn (mut r ApiTokensRepo) touch_last_used(id int, now i64) ! {
	r.db.exec_param_many('UPDATE apitoken SET last_used_at = $1 WHERE id = $2', [
		now.str(),
		id.str(),
	])!
}

pub fn (mut r ApiTokensRepo) revoke_by_hash(token_hash string, now i64) !bool {
	rows := r.db.exec_param_many('UPDATE apitoken SET revoked_at = $1 WHERE token_hash = $2 AND revoked_at = 0 RETURNING id',
		[now.str(), token_hash])!
	return rows.len > 0
}

fn api_token_from_row(row pg.Row) ApiToken {
	return ApiToken{
		id:           row.val(0).int()
		user_id:      row.val(1).int()
		token_hash:   row.val(2)
		created_at:   row.val(3).i64()
		expires_at:   row.val(4).i64()
		last_used_at: row.val(5).i64()
		revoked_at:   row.val(6).i64()
		scopes:       row.val(7)
	}
}
