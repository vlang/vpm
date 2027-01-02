module config

import encoding.hex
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
	// AES-256 key that encrypts stored GitHub tokens. Empty: store them as they are.
	token_key []u8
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
	// IP addresses of the reverse proxies whose X-Forwarded-For header is believed.
	trusted_proxies []string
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
			token_key: parse_token_key(cfg.value('auth.token_key').default_to('').string())!
		}
		gh:           Github{
			client_id: cfg.value_opt('github.client_id')!.string()
			secret:    cfg.value_opt('github.secret')!.string()
		}
		http:         HTTP{
			port:            cfg.value('http.port').default_to(8080).int()
			trusted_proxies: cfg.value('http.trusted_proxies').default_to([]toml.Any{}).array().map(it.string())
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

fn parse_token_key(value string) ![]u8 {
	if value == '' {
		return []u8{}
	}
	key := hex.decode(value) or { []u8{} }
	if value.len != 64 || key.len != 32 {
		return error('auth.token_key must be 64 hexadecimal characters (32 bytes)')
	}
	return key
}

pub fn generate(path string) ! {
	return error('not implemented')
}
