module main

import entity { ApiToken, DeviceAuth }
import net.http
import x.json2

fn test_hash_token_is_sha256_hex_and_deterministic() {
	assert hash_token('V') == 'de5a6f78116eca62d7fc5ce159d23ae6b889b365a1739ad2cf36f925a140d0cc'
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
	for _ in 0 .. 32 {
		generated := generate_user_code()!
		for c in generated.replace('-', '') {
			assert c in user_code_alphabet.bytes()
		}
	}
}

fn test_device_poll_lifecycle() {
	now := i64(1_700_000_000)
	mut rec := DeviceAuth{
		status:     entity.device_status_pending
		expires_at: now + device_code_ttl_secs
	}
	assert device_poll_error(rec, now) == 'authorization_pending'

	rec.last_polled_at = now
	assert device_poll_error(rec, now + 2) == 'slow_down'
	assert device_poll_error(rec, now + device_poll_interval) == 'authorization_pending'
	assert device_poll_error(rec, now + device_code_ttl_secs) == 'expired_token'

	rec.status = entity.device_status_approved
	assert device_poll_error(rec, now) == ''
	assert device_poll_error(rec, now + device_code_ttl_secs) == 'expired_token'

	rec.status = entity.device_status_consumed
	assert device_poll_error(rec, now) == 'expired_token'
}

fn test_api_token_scope_checks() {
	assert ApiToken{
		scopes: 'publish'
	}.has_scope(entity.api_token_scope_publish)
	assert ApiToken{
		scopes: 'read,publish'
	}.has_scope(entity.api_token_scope_publish)
	assert !ApiToken{
		scopes: 'read,published'
	}.has_scope(entity.api_token_scope_publish)
	assert !ApiToken{}.has_scope(entity.api_token_scope_publish)
	assert !ApiToken{
		scopes: 'publish'
	}.has_scope('')
}

fn test_api_package_error_status() {
	assert api_package_error_status('You do not have push access to this repository in org') == http.Status.forbidden
	assert api_package_error_status('This URL has already been submitted') == http.Status.conflict
	assert api_package_error_status('A package with this name already exists') == http.Status.conflict
	assert api_package_error_status('This package URL does not exist (404)') == http.Status.not_found
	assert api_package_error_status('not valid mod name') == http.Status.bad_request
}

fn test_auth_entities_json_excludes_secrets() {
	assert !json2.encode(ApiToken{
		token_hash: 'hash-of-secret-token'
	}).contains('hash-of-secret-token')
	assert !json2.encode(DeviceAuth{
		device_code_hash: 'hash-of-device-code'
	}).contains('hash-of-device-code')
}

fn test_rate_limiter_window_and_retry_after() {
	mut limiter := new_rate_limiter(10, 600)
	now := i64(1_800_000_000)
	for i in 0 .. 10 {
		assert limiter.allow('10.0.0.1', now + i) == 0
	}
	assert limiter.allow('10.0.0.1', now + 10) == 590
	// Another key has its own budget.
	assert limiter.allow('10.0.0.2', now + 10) == 0
	// The next window starts with a full budget.
	assert limiter.allow('10.0.0.1', now + 601) == 0
}

fn test_rate_limiter_is_bounded() {
	mut limiter := new_rate_limiter(10, 60)
	now := i64(1_800_000_000)
	for i in 0 .. rate_limiter_max_keys + 25 {
		limiter.allow('ip-${i}', now)
	}
	assert limiter.windows.len == rate_limiter_max_keys
	// Expired windows are deleted first.
	limiter.allow('late', now + 60)
	assert limiter.windows.len == 1
}

fn test_poll_limit_exceeds_the_polls_of_a_waiting_client() {
	assert device_max_polls > device_code_ttl_secs / device_poll_interval
}
