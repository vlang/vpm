module repo

import db.pg
import entity { User }
import rand

fn new_temp_test_db() !(&pg.DB, string) {
	name := 'vpm_test_${rand.u32()}'
	mut bootstrap := pg.connect(pg.Config{
		host:   'localhost'
		dbname: 'postgres'
		user:   'postgres'
	})!
	bootstrap.exec('CREATE DATABASE ${name}')!
	bootstrap.close()!
	db := pg.connect(pg.Config{
		host:   'localhost'
		dbname: name
		user:   'postgres'
	})!
	return db, name
}

fn drop_temp_test_db(name string) {
	mut bootstrap := pg.connect(pg.Config{
		host:   'localhost'
		dbname: 'postgres'
		user:   'postgres'
	}) or { return }
	bootstrap.exec('DROP DATABASE IF EXISTS ${name}') or {}
	bootstrap.close() or {}
}

fn test_user_migration_adds_github_token() {
	mut db, db_name := new_temp_test_db() or {
		eprintln('skipping: no local postgres reachable: ${err}')
		return
	}
	defer {
		db.close() or {}
		drop_temp_test_db(db_name)
	}

	db.exec('CREATE TABLE "user" (
		id SERIAL PRIMARY KEY,
		github_id INT,
		username TEXT UNIQUE,
		avatar_url TEXT,
		is_blocked BOOL,
		block_reason TEXT,
		is_admin BOOL,
		random_id TEXT,
		created_at TIMESTAMP,
		updated_at TIMESTAMP
	)') or {
		eprintln('skipping: could not create pre-migration test table: ${err}')
		return
	}

	db.exec('INSERT INTO "user" (username, random_id) VALUES (\'preexisting\', \'abc\')') or {
		eprintln('skipping: could not seed test row: ${err}')
		return
	}

	migrate_users(db) or {
		assert false, 'migrate_users should upgrade an existing table, not fail: ${err}'
		return
	}

	mut users_repo := users(db, []u8{})
	seeded := users_repo.get_by_name('preexisting') or {
		assert false, 'seeded user should still be readable after migration'
		return
	}

	users_repo.update_github_token(seeded.id, 'a-real-token') or {
		assert false, 'github_token column should exist and be writable after migrate_users: ${err}'
		return
	}

	user := users_repo.get_by_id(seeded.id) or {
		assert false, 'seeded user should still be readable after update'
		return
	}
	assert user.github_token == 'a-real-token'
	assert user.username == 'preexisting'
}

fn test_get_by_name_after_insert() {
	mut db, db_name := new_temp_test_db() or {
		eprintln('skipping: no local postgres reachable: ${err}')
		return
	}
	defer {
		db.close() or {}
		drop_temp_test_db(db_name)
	}

	migrate_users(db) or {
		assert false, 'migrate_users should succeed on a clean database: ${err}'
		return
	}

	new_user := User{
		username:  'fresh-install-user'
		random_id: 'xyz'
	}
	sql db {
		insert new_user into User
	} or {
		assert false, 'insert should succeed on a freshly migrated table: ${err}'
		return
	}

	mut users_repo := users(db, []u8{})
	found := users_repo.get_by_name('fresh-install-user') or {
		assert false, 'get_by_name should find the just-inserted user on a clean install'
		return
	}
	assert found.username == 'fresh-install-user'
	assert found.random_id == 'xyz'

	db.q_int('select id from "User" where username=\'fresh-install-user\'') or {
		assert err.msg().contains('User') || err.msg().contains('does not exist')
		return
	}
	assert false, 'a raw query against "User" should fail on this schema'
}

fn test_github_tokens_are_encrypted_with_a_key() {
	mut db, db_name := new_temp_test_db() or {
		eprintln('skipping: no local postgres reachable: ${err}')
		return
	}
	defer {
		db.close() or {}
		drop_temp_test_db(db_name)
	}
	migrate_users(db)!
	new_user := User{
		username: 'alice'
	}
	sql db {
		insert new_user into User
	}!
	stored_token := fn [mut db] () !string {
		return db.exec('SELECT github_token FROM "user"')![0].val(0)
	}
	key := [u8(1)].repeat(32)
	plain := users(db, []u8{})
	encrypted := users(db, key)
	id := plain.get_by_name('alice')?.id

	// Without a key the token is stored as it is, and stays readable when a key is configured.
	plain.update_github_token(id, 'gho_secret')!
	assert stored_token()! == 'gho_secret'
	assert encrypted.get_by_id(id)?.github_token == 'gho_secret'

	encrypted.update_github_token(id, 'gho_secret')!
	first := stored_token()!
	assert first.starts_with(encrypted_token_prefix)
	assert !first.contains('gho_secret')
	assert encrypted.get_by_id(id)?.github_token == 'gho_secret'
	assert encrypted.get_by_name('alice')?.github_token == 'gho_secret'
	encrypted.update_github_token(id, 'gho_secret')!
	assert stored_token()! != first, 'every encryption must use a new nonce'

	// Ciphertext is never returned as a token.
	assert plain.get_by_id(id)?.github_token == ''
	assert users(db, [u8(2)].repeat(32)).get_by_id(id)?.github_token == ''
	db.exec('UPDATE "user" SET github_token = left(github_token, -2)')!
	assert encrypted.get_by_id(id)?.github_token == ''
	db.exec('UPDATE "user" SET github_token = \'enc:v1:zz\'')!
	assert encrypted.get_by_id(id)?.github_token == ''
}
