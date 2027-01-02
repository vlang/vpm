module repo

import crypto.aes
import crypto.rand
import encoding.hex
import orm
import entity { User }

const encrypted_token_prefix = 'enc:v1:'

pub struct UsersRepo {
mut:
	db orm.Connection @[required]
	// AES-256 key for stored GitHub tokens; empty stores them as they are.
	token_key []u8
}

pub fn migrate_users(db orm.Connection) ! {
	sql db {
		create table User
	}!
	mut db_mut := db
	db_mut.execute('ALTER TABLE "user" ADD COLUMN IF NOT EXISTS github_token TEXT NOT NULL DEFAULT \'\'')!
}

pub fn users(db orm.Connection, token_key []u8) UsersRepo {
	return UsersRepo{
		db:        db
		token_key: token_key
	}
}

fn (u UsersRepo) get(id int, random_id string) ?User {
	users := sql u.db {
		select from User where id == id && random_id == random_id
	} or { return none }
	return u.first(users)
}

fn (u UsersRepo) get_by_id(id int) ?User {
	users := sql u.db {
		select from User where id == id
	} or { return none }
	return u.first(users)
}

fn (u UsersRepo) get_by_name(username string) ?User {
	users := sql u.db {
		select from User where username == username
	} or { return none }
	return u.first(users)
}

// first returns the first user with a decrypted GitHub token. A token that the current key
// cannot decrypt is returned empty, so that the user has to log in again.
fn (u UsersRepo) first(users []User) ?User {
	if users.len == 0 {
		return none
	}
	return User{
		...users[0]
		github_token: decrypt_token(u.token_key, users[0].github_token) or { '' }
	}
}

// update_github_token stores the user's GitHub token, encrypted if a key is configured.
pub fn (u UsersRepo) update_github_token(user_id int, token string) ! {
	stored := if u.token_key.len > 0 { encrypt_token(u.token_key, token)! } else { token }
	sql u.db {
		update User set github_token = stored where id == user_id
	}!
}

// update_random_id replaces the user's session secret, which ends the current sessions.
pub fn (u UsersRepo) update_random_id(user_id int, random_id string) ! {
	sql u.db {
		update User set random_id = random_id where id == user_id
	}!
}

// encrypt_token returns `enc:v1:` followed by the hex encoded nonce and AES-256-GCM ciphertext.
fn encrypt_token(key []u8, token string) !string {
	nonce := rand.bytes(aes.gcm_nonce_size)!
	gcm := aes.new_aes_gcm(key)!
	return encrypted_token_prefix + hex.encode(nonce) +
		hex.encode(gcm.encrypt(token.bytes(), nonce, []u8{})!)
}

// decrypt_token returns tokens that were stored without encryption unchanged.
fn decrypt_token(key []u8, stored string) !string {
	if !stored.starts_with(encrypted_token_prefix) {
		return stored
	}
	data := hex.decode(stored[encrypted_token_prefix.len..])!
	if key.len == 0 || data.len <= aes.gcm_nonce_size {
		return error('cannot decrypt the stored token')
	}
	gcm := aes.new_aes_gcm(key)!
	return gcm.decrypt(data[aes.gcm_nonce_size..], data[..aes.gcm_nonce_size], []u8{})!.bytestr()
}
