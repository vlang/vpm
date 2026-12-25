module main

import config
import entity { ApiToken, User }
import repo

fn test_token_encryption_roundtrip_and_legacy_plaintext() {
	key := config.Config{
		jwt: config.JWT{ secret: 'unit-test-secret' }
		gh:  config.Github{ client_id: 'Iv1.unit' }
	}.token_encryption_key()
	assert key.len == 32

	plaintext := 'gho_unit_test_access_token_1234567890'
	sealed := repo.encrypt_token_value(key, plaintext) or {
		assert false, 'encrypt should succeed: ${err}'
		return
	}
	assert sealed.starts_with(repo.encrypted_token_prefix)
	assert !sealed.contains(plaintext)
	opened := repo.decrypt_token_value(key, sealed) or {
		assert false, 'decrypt should succeed: ${err}'
		return
	}
	assert opened == plaintext

	// Fresh nonce on every seal.
	other := repo.encrypt_token_value(key, plaintext)!
	assert other != sealed
	assert repo.decrypt_token_value(key, other)! == plaintext

	// Legacy plaintext rows keep working.
	assert repo.decrypt_token_value(key, plaintext)! == plaintext
	assert repo.decrypt_token_value(key, '')! == ''

	// Tampered ciphertext is rejected by the GCM tag.
	mut tampered := sealed.clone()
	tampered = tampered[..tampered.len - 1] + '0'
	if _ := repo.decrypt_token_value(key, tampered) {
		assert false, 'tampered ciphertext must fail authentication'
	}

	// Wrong key cannot decrypt.
	wrong_key := config.Config{
		jwt: config.JWT{ secret: 'other-secret' }
		gh:  config.Github{ client_id: 'Iv1.unit' }
	}.token_encryption_key()
	if _ := repo.decrypt_token_value(wrong_key, sealed) {
		assert false, 'wrong key must fail authentication'
	}
}

fn test_token_encryption_key_precedence() {
	derived := config.Config{
		jwt: config.JWT{ secret: 's' }
		gh:  config.Github{ client_id: 'c' }
	}.token_encryption_key()
	explicit := config.Config{
		jwt:  config.JWT{ secret: 's' }
		gh:   config.Github{ client_id: 'c' }
		auth: config.Auth{ token_key: 'explicit-key-material' }
	}.token_encryption_key()
	assert derived.len == 32
	assert explicit.len == 32
	assert explicit != derived

	sealed := repo.encrypt_token_value(explicit, 'token')!
	assert repo.decrypt_token_value(explicit, sealed)! == 'token'
	if _ := repo.decrypt_token_value(derived, sealed) {
		assert false, 'derived key must not decrypt explicit-key ciphertext'
	}
}

fn test_github_token_expiry_and_refresh_decision() {
	now := i64(1_800_000_000)
	assert github_token_expiry_from(28800, now) == now + 28800
	assert github_token_expiry_from(0, now) == 0
	assert github_token_expiry_from(-1, now) == 0

	assert !github_token_needs_refresh(0, now, github_token_refresh_margin_secs)
	assert !github_token_needs_refresh(now + 600, now, github_token_refresh_margin_secs)
	assert github_token_needs_refresh(now + 300, now, github_token_refresh_margin_secs)
	assert github_token_needs_refresh(now + 299, now, github_token_refresh_margin_secs)
	assert github_token_needs_refresh(now - 1, now, github_token_refresh_margin_secs)
}

fn test_github_token_response_parsing() {
	json_resp := '{"access_token":"gho_new","refresh_token":"ghr_new","expires_in":28800,"scope":"read:org,offline_access"}'
	parsed := parse_github_token_response(json_resp)!
	assert parsed.access_token == 'gho_new'
	assert parsed.refresh_token == 'ghr_new'
	assert parsed.expires_in == 28800

	form_resp := 'access_token=gho_form&refresh_token=ghr_form&expires_in=28800'
	form_parsed := parse_github_token_response(form_resp)!
	assert form_parsed.access_token == 'gho_form'
	assert form_parsed.refresh_token == 'ghr_form'
	assert form_parsed.expires_in == 28800

	// GHES ignores offline_access and returns neither refresh_token nor expires_in.
	ghes := parse_github_token_response('{"access_token":"ghp_pat","scope":"read:org"}')!
	assert ghes.access_token == 'ghp_pat'
	assert ghes.refresh_token == ''
	assert ghes.expires_in == 0

	// expires_in without refresh_token also leaves no expiry.
	no_refresh := parse_github_token_response('{"access_token":"gho_yes","expires_in":28800}')!
	assert no_refresh.refresh_token == ''
	assert no_refresh.expires_in == 0

	if _ := parse_github_token_response('{"error":"bad_verification_code"}') {
		assert false, 'OAuth error response must fail'
	}
	if _ := parse_github_token_response('') {
		assert false, 'empty OAuth response must fail'
	}
}

fn test_api_token_publish_scope_checks() {
	publish := ApiToken{
		id:     1
		scopes: 'publish'
	}
	assert publish.has_scope(entity.api_token_scope_publish)
	assert api_token_has_scope('publish', entity.api_token_scope_publish)
	assert api_token_has_scope('read, publish ,write', entity.api_token_scope_publish)
	assert !api_token_has_scope('read,published', entity.api_token_scope_publish)
	assert !api_token_has_scope('', entity.api_token_scope_publish)

	read_only := ApiToken{
		id:     2
		scopes: 'read'
	}
	assert !read_only.has_scope(entity.api_token_scope_publish)
	assert !publish.has_scope('')
}

fn test_api_require_publish_scope_cookie_vs_bearer() {
	cookie_ctx := Context{
		cur_user: User{ id: 7, username: 'alice' }
	}
	api_require_publish_scope(cookie_ctx) or { assert false, 'cookie session should have full access' }

	bearer_publish := Context{
		cur_user:         User{ id: 7, username: 'alice' }
		api_token_hash:   'hash'
		api_token_scopes: 'publish'
	}
	api_require_publish_scope(bearer_publish) or { assert false, 'publish bearer should pass' }

	bearer_read := Context{
		cur_user:         User{ id: 7, username: 'alice' }
		api_token_hash:   'hash'
		api_token_scopes: 'read'
	}
	api_require_publish_scope(bearer_read) or {
		assert err.msg() == 'token lacks publish scope'
		return
	}
	assert false, 'non-publish bearer must be rejected'
}

fn test_rate_limiter_window_and_retry_after() {
	mut limiter := new_rate_limiter()
	now := i64(1_800_000_000)
	for i := 0; i < device_code_rate_limit; i++ {
		mut allowed, mut retry := limiter.allow('10.0.0.1', now + i, device_code_rate_limit,
			device_code_rate_window_secs)
		assert allowed
		assert retry == 0
	}
	mut allowed, mut retry := limiter.allow('10.0.0.1', now + device_code_rate_limit,
		device_code_rate_limit, device_code_rate_window_secs)
	assert !allowed
	assert retry > 0 && retry <= device_code_rate_window_secs

	// Different IP has its own budget.
	allowed, _ = limiter.allow('10.0.0.2', now, device_code_rate_limit,
		device_code_rate_window_secs)
	assert allowed

	// Sliding window frees capacity once old hits expire.
	allowed, _ = limiter.allow('10.0.0.1', now + device_code_rate_window_secs + 1,
		device_code_rate_limit, device_code_rate_window_secs)
	assert allowed
}

fn test_rate_limiter_is_bounded() {
	mut limiter := new_rate_limiter()
	now := i64(1_800_000_000)
	for i := 0; i < rate_limiter_max_keys + 25; i++ {
		limiter.allow('ip-${i}', now, 10, 60)
	}
	assert limiter.len() <= rate_limiter_max_keys
}

fn test_authorize_urls_include_offline_access() {
	app := &App{
		config: config.Config{
			gh: config.Github{ client_id: 'Iv1.unit' }
		}
	}
	link := app.login_link()
	assert link.contains('scope=read:org+offline_access')
	assert app.login_link_for_device('ABCD-EFGH').contains('offline_access')

	cli_url := github_cli_authorize_url('Iv1.unit', 'site-state', 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM')
	assert cli_url.contains('scope=read:org+offline_access')
	assert cli_url.contains('code_challenge_method=S256')
	assert cli_url.contains('state=site-state')
}
