module main

import entity { ApiToken, CliAuth, DeviceAuth }
import net.http
import x.json2

fn test_hash_token_is_sha256_hex_and_deterministic() {
	assert hash_token('V') == 'de5a6f78116eca62d7fc5ce159d23ae6b889b365a1739ad2cf36f925a140d0cc'
	tok := '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
	hashed := hash_token(tok)
	assert hashed.len == 64
	assert hashed == hash_token(tok)
	assert hashed != tok
}

fn test_api_token_expiry_and_revocation() {
	now := i64(1_700_000_000)
	tok := ApiToken{
		id:         1
		user_id:    7
		token_hash: hash_token('opaque-token')
		created_at: now - 100
		expires_at: now + 100
	}
	assert tok.is_usable(now)
	assert !tok.is_usable(now + 100)

	revoked := ApiToken{
		...tok
		revoked_at: now - 1
	}
	assert !revoked.is_usable(now)
}

fn test_bearer_token_header_parsing() {
	assert bearer_token_from_header('Bearer abc.def') == 'abc.def'
	assert bearer_token_from_header('bearer   abc123  ') == 'abc123'
	assert bearer_token_from_header('token abc') == ''
	assert bearer_token_from_header('Bearer') == ''
	assert bearer_token_from_header('') == ''
}

fn test_user_code_generation_and_normalization() {
	code := generate_user_code()!
	assert code.len == 9
	assert code[4] == `-`
	assert normalize_user_code(code) == code
	assert normalize_user_code(code.to_lower()) == code
	assert normalize_user_code('  ' + code.replace('-', ' ') + ' ') == code
	assert normalize_user_code('ABCD-EFGH!') == ''
	assert normalize_user_code('III-0000') == ''
	assert normalize_user_code('ABCD-EFG') == ''
	assert normalize_user_code('ABCD-EFGHIJK') == ''
	// Unambiguous alphabet excludes 0, 1, I, O.
	for i := 0; i < 32; i++ {
		generated := generate_user_code()!
		for c in generated.replace('-', '') {
			assert c in user_code_alphabet.bytes()
		}
	}
}

fn test_device_poll_lifecycle() {
	now := i64(1_700_000_000)
	mut rec := DeviceAuth{
		device_code_hash: hash_token('device-code')
		user_code:        'ABCD-EFGH'
		status:           entity.device_status_pending
		created_at:       now
		expires_at:       now + device_code_ttl_secs
		interval_secs:    device_poll_interval
	}
	pending_code, pending_interval := device_poll_outcome(rec, now)
	assert pending_code == 'authorization_pending'
	assert pending_interval == 0

	rec.last_polled_at = now
	slow_code, slow_interval := device_poll_outcome(rec, now + 2)
	assert slow_code == 'slow_down'
	assert slow_interval == device_poll_interval

	ready_code, ready_interval := device_poll_outcome(rec, now + device_poll_interval)
	assert ready_code == 'authorization_pending'
	assert ready_interval == 0

	expired_code, _ := device_poll_outcome(rec, now + device_code_ttl_secs)
	assert expired_code == 'expired_token'

	rec.status = entity.device_status_denied
	denied_code, _ := device_poll_outcome(rec, now)
	assert denied_code == 'access_denied'

	rec.status = entity.device_status_approved
	rec.pending_token = 'plaintext-site-token'
	approved_code, approved_interval := device_poll_outcome(rec, now)
	assert approved_code == ''
	assert approved_interval == 0

	rec.status = entity.device_status_consumed
	consumed_code, _ := device_poll_outcome(rec, now)
	assert consumed_code == 'expired_token'
}

fn test_pkce_s256_challenge_and_verification() {
	// RFC 7636 Appendix B test vector.
	verifier := 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'
	challenge := pkce_s256_challenge(verifier)!
	assert challenge == 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM'
	assert is_valid_s256_challenge(challenge)
	assert verify_pkce_challenge(verifier, challenge)
	assert !verify_pkce_challenge(verifier + 'x', challenge)
	assert !verify_pkce_challenge('short', challenge)
	assert !verify_pkce_challenge(verifier, 'invalid-challenge-with-padding=')
	assert !is_valid_s256_challenge('abcd')
}

fn test_loopback_redirect_uri_validation() {
	assert validate_loopback_redirect_uri('http://127.0.0.1:43210/callback')! == 'http://127.0.0.1:43210/callback'
	assert validate_loopback_redirect_uri('http://[::1]:8080/callback')! == 'http://[::1]:8080/callback'
	invalid := [
		'https://127.0.0.1:8080/callback'
		'http://127.0.0.1/callback'
		'http://localhost:8080/callback'
		'http://evil.com:8080/callback'
		'http://127.0.0.1:8080/other'
		'http://127.0.0.1:8080/callback?x=1'
		'http://127.0.0.1:8080/callback#frag'
		'http://user@127.0.0.1:8080/callback'
		'http://127.0.0.1:99999/callback'
		''
	]
	for uri in invalid {
		valid := validate_loopback_redirect_uri(uri) or { '' }
		assert valid == '', 'should reject ${uri}'
	}
}

fn test_same_origin_check() {
	assert is_same_origin_header('https://vpm.vlang.io', 'vpm.vlang.io', 'https://vpm.vlang.io')
	assert !is_same_origin_header('http://vpm.vlang.io', 'vpm.vlang.io', 'https://vpm.vlang.io')
	assert !is_same_origin_header('https://evil.example', 'vpm.vlang.io', 'https://vpm.vlang.io')
	assert !is_same_origin_header('null', 'vpm.vlang.io', 'https://vpm.vlang.io')
	assert !is_same_origin_header('', 'vpm.vlang.io', 'https://vpm.vlang.io')
	assert is_same_origin_header('http://localhost:8081/settings', 'localhost:8081', '')
	assert !is_same_origin_header('http://localhost:8082/settings', 'localhost:8081', '')
}

fn test_api_require_auth_behavior() {
	ctx := Context{
		cur_user: entity.User{
			id:       7
			username: 'alice'
		}
	}
	api_require_auth(ctx) or { assert false, 'authenticated context should pass' }
}

fn test_api_require_auth_rejects_unauthenticated() {
	ctx := Context{}
	api_require_auth(ctx) or {
		assert err.msg() == 'authentication required'
		return
	}
	assert false, 'unauthenticated request should fail'
}

fn test_api_require_auth_reports_bad_bearer() {
	ctx := Context{
		bearer_auth_failed: true
	}
	api_require_auth(ctx) or {
		assert err.msg() == 'invalid or expired bearer token'
		return
	}
	assert false, 'failed bearer request should fail'
}

fn test_api_package_error_status() {
	assert api_package_error_status('You do not have push access to this repository in org') == http.Status.forbidden
	assert api_package_error_status('This URL has already been submitted') == http.Status.conflict
	assert api_package_error_status('This package URL does not exist (404)') == http.Status.not_found
	assert api_package_error_status('not valid mod name') == http.Status.bad_request
}

fn test_client_state_validation() {
	assert is_valid_client_state('random-client-state-123')
	assert !is_valid_client_state('')
	assert !is_valid_client_state('state with spaces')
	assert !is_valid_client_state('x'.repeat(129))
}

fn test_auth_entities_json_excludes_secrets() {
	api_token := ApiToken{
		id:         1
		user_id:    2
		token_hash: 'hash-of-secret-token'
	}
	encoded_token := json2.encode(api_token)
	assert !encoded_token.contains('hash-of-secret-token')

	device := DeviceAuth{
		id:               1
		device_code_hash: 'hash-of-device-code'
		user_code:        'ABCD-EFGH'
		pending_token:    'plaintext-site-token'
	}
	encoded_device := json2.encode(device)
	assert !encoded_device.contains('hash-of-device-code')
	assert !encoded_device.contains('plaintext-site-token')
	assert encoded_device.contains('ABCD-EFGH')

	cli := CliAuth{
		id:              1
		site_state_hash: 'hash-of-site-state'
		redirect_uri:    'http://127.0.0.1:43210/callback'
		code_challenge:  'pkce-challenge'
		client_state:    'client-state'
	}
	encoded_cli := json2.encode(cli)
	assert !encoded_cli.contains('hash-of-site-state')
	assert !encoded_cli.contains('pkce-challenge')
	assert !encoded_cli.contains('client-state')
	assert encoded_cli.contains('http://127.0.0.1:43210/callback')
}
