module config

const github = '[github]\nclient_id = "id"\nsecret = "secret"\n'

fn test_new_options_are_not_required() {
	conf := parse(github)!
	assert conf.auth.token_key == []u8{}
	assert conf.http.trusted_proxies == []string{}
	assert parse('${github}[auth]\ntoken_key = ""')!.auth.token_key == []u8{}
}

fn test_trusted_proxies() {
	conf := parse('${github}[http]\nport = 8081\ntrusted_proxies = ["127.0.0.1", "::1"]')!
	assert conf.http.port == 8081
	assert conf.http.trusted_proxies == ['127.0.0.1', '::1']
}

fn test_token_key_is_32_hex_encoded_bytes() {
	conf := parse('${github}[auth]\ntoken_key = "${'0f'.repeat(32)}"')!
	assert conf.auth.token_key == [u8(0x0f)].repeat(32)
	for bad in ['secret', '0f'.repeat(16), '0f'.repeat(33), 'zz'.repeat(32), '0x' + '0f'.repeat(31)] {
		if _ := parse('${github}[auth]\ntoken_key = "${bad}"') {
			assert false, 'token_key ${bad} must be rejected'
		}
	}
}
