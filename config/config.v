module config

import crypto.sha256
import os
import toml

pub struct Config {
pub mut:
	root_url     string
	jwt          JWT
	auth         Auth
	gh           Github
	http         HTTP
	pg           Postgres
	is_dev       bool
	dev_user     string
	storage_path string
}

pub struct Auth {
pub mut:
	// Optional 32-byte-key material for encrypting stored GitHub tokens.
	// When empty, the key is derived from jwt.secret and github.client_id.
	token_key string
}

pub struct JWT {
pub mut:
	secret string
}

pub struct Github {
pub mut:
	client_id string
	secret    string
}

pub struct HTTP {
pub mut:
	root_url string
	port     int
}

pub struct Postgres {
pub mut:
	host     string
	port     int
	user     string
	password string
	db       string
}

pub fn parse_file(path string) !Config {
	if !os.exists(path) {
		return error('config file does not exist')
	}

	data := os.read_file(path)!
	return parse(data)
}

pub fn parse(data string) !Config {
	cfg := toml.parse_text(data) or { return error('failed to parse toml: ${err}') }

	return Config{
		root_url:     cfg.value('root_url').default_to('http://localhost:8080').string()
		jwt:          JWT{
			secret: cfg.value('jwt.secret').default_to('very_secure_secret').string()
		}
		auth:         Auth{
			token_key: cfg.value('auth.token_key').default_to('').string()
		}
		gh:           Github{
			client_id: cfg.value_opt('github.client_id')!.string()
			secret:    cfg.value_opt('github.secret')!.string()
		}
		http:         HTTP{
			port: cfg.value('http.port').default_to(8080).int()
		}
		pg:           Postgres{
			host:     cfg.value('postgres.host').default_to('localhost').string()
			port:     cfg.value('postgres.port').default_to(5432).int()
			user:     cfg.value('postgres.user').default_to('vpm').string()
			password: cfg.value('postgres.password').default_to('vpm').string()
			db:       cfg.value('postgres.db').default_to('vpm').string()
		}
		is_dev:       cfg.value('is_dev').default_to('false').bool()
		dev_user:     cfg.value('dev_user').default_to('test_user').string()
		storage_path: cfg.value('storage_path').default_to('./vpm_storage').string()
	}
}

// token_encryption_key returns a 32-byte AES-256 key for stored GitHub tokens.
// An explicit [auth] token_key takes precedence; otherwise derive a stable key
// from the JWT secret and GitHub OAuth client id.
pub fn (c Config) token_encryption_key() []u8 {
	material := if c.auth.token_key != '' {
		c.auth.token_key
	} else {
		'${c.jwt.secret}:${c.gh.client_id}'
	}
	return sha256.sum256(material.bytes())
}

pub fn generate(path string) ! {
	return error('not implemented')
}
