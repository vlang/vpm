module repo

import crypto.aes
import crypto.rand as crand
import crypto.sha256
import encoding.hex
import orm
import entity { User }

pub const encrypted_token_prefix = 'enc:v1:'

// default_token_key is used only when a caller does not supply a key (tests and
// standalone repo usage). Production code passes the key derived from config.
fn default_token_key() []u8 {
	return sha256.sum256('vpm:default-token-encryption-key'.bytes())
}

// encrypt_token_value seals a plaintext token with AES-256-GCM and returns
// `enc:v1:` + hex(12-byte nonce || ciphertext || 16-byte tag).
pub fn encrypt_token_value(key []u8, plaintext string) !string {
	if key.len != 32 {
		return error('token encryption key must be 32 bytes')
	}
	if plaintext == '' {
		return ''
	}
	nonce := crand.bytes(aes.gcm_nonce_size)!
	g := aes.new_aes_gcm(key)!
	ciphertext := g.encrypt(plaintext.bytes(), nonce, []u8{})!
	return encrypted_token_prefix + hex.encode(nonce, hex.EncodeParams{}) +
		hex.encode(ciphertext, hex.EncodeParams{})
}

// decrypt_token_value transparently handles legacy plaintext rows (no prefix)
// and authenticated `enc:v1:` ciphertext. Callers must never log the result.
pub fn decrypt_token_value(key []u8, stored string) !string {
	if !stored.starts_with(encrypted_token_prefix) {
		return stored
	}
	if key.len != 32 {
		return error('token encryption key must be 32 bytes')
	}
	payload := hex.decode(stored[encrypted_token_prefix.len..])!
	if payload.len <= aes.gcm_nonce_size + aes.gcm_tag_size {
		return error('encrypted token is truncated')
	}
	nonce := payload[..aes.gcm_nonce_size]
	ciphertext := payload[aes.gcm_nonce_size..]
	g := aes.new_aes_gcm(key)!
	plaintext := g.decrypt(ciphertext, nonce, []u8{})!
	return plaintext.bytestr()
}

pub struct UsersRepo {
mut:
	db        orm.Connection @[required]
	token_key []u8
}

pub fn migrate_users(db orm.Connection) ! {
	sql db {
		create table User
	}!
	mut db_mut := db
	db_mut.execute('ALTER TABLE "user" ADD COLUMN IF NOT EXISTS github_token TEXT NOT NULL DEFAULT \'\'')!
	db_mut.execute('ALTER TABLE "user" ADD COLUMN IF NOT EXISTS github_refresh_token TEXT NOT NULL DEFAULT \'\'')!
	db_mut.execute('ALTER TABLE "user" ADD COLUMN IF NOT EXISTS github_token_expires_at BIGINT NOT NULL DEFAULT 0')!
}

pub fn users(db orm.Connection, key ...[]u8) UsersRepo {
	encryption_key := if key.len > 0 && key[0].len == 32 {
		key[0]
	} else {
		default_token_key()
	}
	return UsersRepo{
		db:        db
		token_key: encryption_key
	}
}

fn (u UsersRepo) get(id int, random_id string) ?User {
	users := sql u.db {
		select from User where id == id && random_id == random_id
	} or { return none }
	if users.len == 0 {
		return none
	}
	return users[0]
}

pub fn (u UsersRepo) get_by_id(id int) ?User {
	users := sql u.db {
		select from User where id == id
	} or { return none }
	if users.len == 0 {
		return none
	}
	return users[0]
}

fn (u UsersRepo) get_by_name(username string) ?User {
	users := sql u.db {
		select from User where username == username
	} or { return none }
	if users.len == 0 {
		return none
	}
	return users[0]
}

// update_github_token upgrades a legacy plaintext row to encrypted storage.
pub fn (u UsersRepo) update_github_token(user_id int, token string) ! {
	encrypted := encrypt_token_value(u.token_key, token)!
	sql u.db {
		update User set github_token = encrypted where id == user_id
	}!
}

// update_github_tokens stores both OAuth tokens encrypted and the Unix-seconds
// expiry. An empty refresh token (GHES) or missing expires_in yields no expiry.
pub fn (u UsersRepo) update_github_tokens(user_id int, access_token string, refresh_token string, expires_at i64) ! {
	encrypted_access := encrypt_token_value(u.token_key, access_token)!
	encrypted_refresh := encrypt_token_value(u.token_key, refresh_token)!
	sql u.db {
		update User set github_token = encrypted_access, github_refresh_token = encrypted_refresh,
			github_token_expires_at = expires_at where id == user_id
	}!
}

// github_tokens_for_user returns decrypted tokens and the stored expiry.
pub fn (u UsersRepo) github_tokens_for_user(user_id int) !GitHubTokenValues {
	user := u.get_by_id(user_id) or { return error('user not found') }
	access := decrypt_token_value(u.token_key, user.github_token)!
	refresh := decrypt_token_value(u.token_key, user.github_refresh_token)!
	return GitHubTokenValues{
		access_token:  access
		refresh_token: refresh
		expires_at:    user.github_token_expires_at
	}
}

pub struct GitHubTokenValues {
pub mut:
	access_token  string @[json: '-']
	refresh_token string @[json: '-']
	expires_at    i64
}
