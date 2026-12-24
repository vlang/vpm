module main

import crypto.rand as crand
import crypto.sha256
import crypto.subtle
import encoding.base64
import encoding.hex
import net.http
import net.urllib
import time
import veb
import entity { CliAuth, DeviceAuth, User }
import repo
import usecase.package as pkgusecase

const api_token_ttl_secs = 30 * 24 * 60 * 60
const device_code_ttl_secs = 15 * 60
const device_poll_interval = 5
const cli_auth_ttl_secs = 10 * 60
const user_code_alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'

struct DeviceCodeResponse {
	device_code      string @[json: 'device_code']
	user_code        string @[json: 'user_code']
	verification_uri string @[json: 'verification_uri']
	expires_in       int    @[json: 'expires_in']
	interval         int    @[json: 'interval']
}

struct DeviceTokenResponse {
	access_token string @[json: 'access_token']
	token_type   string @[json: 'token_type']
	expires_in   i64    @[json: 'expires_in']
}

struct SiteTokenResponse {
	access_token string @[json: 'access_token']
	token_type   string @[json: 'token_type']
	username     string @[json: 'username']
}

struct SlowDownResponse {
	error    string @[json: 'error']
	interval int    @[json: 'interval']
}

struct MeResponse {
	id       int    @[json: 'id']
	username string @[json: 'username']
	is_admin bool   @[json: 'is_admin']
}

// secure_random_hex returns byte_count cryptographically secure random bytes
// encoded as lowercase hex (32 bytes => a 64 character opaque token).
fn secure_random_hex(byte_count int) !string {
	bytes := crand.bytes(byte_count)!
	return hex.encode(bytes, hex.EncodeParams{})
}

fn hash_token(token string) string {
	return sha256.hexhash(token)
}

fn bearer_token_from_header(header_value string) string {
	trimmed := header_value.trim_space()
	space_idx := trimmed.index(' ') or { return '' }
	if trimmed[..space_idx].to_lower() != 'bearer' {
		return ''
	}
	return trimmed[space_idx + 1..].trim_space()
}

fn generate_user_code() !string {
	alphabet_bytes := user_code_alphabet.bytes()
	mut chars := []u8{len: 8}
	for i in 0 .. 8 {
		idx := crand.int_u64(u64(alphabet_bytes.len))!
		chars[i] = alphabet_bytes[int(idx)]
	}
	return '${chars[0..4].bytestr()}-${chars[4..8].bytestr()}'
}

// normalize_user_code accepts lowercase, spaces or hyphens and returns the
// canonical uppercase `ABCD-EFGH` form, or '' if too short.
fn normalize_user_code(raw string) string {
	cleaned := raw.trim_space().to_upper().replace('-', '').replace(' ', '')
	if cleaned.len != 8 {
		return ''
	}
	for c in cleaned {
		if !(c in user_code_alphabet.bytes()) {
			return ''
		}
	}
	return '${cleaned[..4]}-${cleaned[4..]}'
}

// device_poll_outcome returns ('', 0) when the device auth is approved and
// consumed by the caller; otherwise an OAuth device-flow error code and the
// retry interval for `slow_down`.
fn device_poll_outcome(rec DeviceAuth, now i64) (string, int) {
	match rec.status {
		entity.device_status_consumed {
			return 'expired_token', 0
		}
		entity.device_status_denied {
			return 'access_denied', 0
		}
		entity.device_status_approved {
			if rec.pending_token == '' {
				return 'expired_token', 0
			}
			return '', 0
		}
		else {}
	}
	if rec.status != entity.device_status_pending || now >= rec.expires_at {
		return 'expired_token', 0
	}
	interval := if rec.interval_secs > 0 { rec.interval_secs } else { device_poll_interval }
	if rec.last_polled_at > 0 && now - rec.last_polled_at < interval {
		return 'slow_down', interval
	}
	return 'authorization_pending', 0
}

// pkce_s256_challenge implements RFC 7636 S256: BASE64URL(SHA256(verifier))
// without padding.
fn pkce_s256_challenge(verifier string) !string {
	if verifier.len < 43 || verifier.len > 128 {
		return error('invalid code_verifier length')
	}
	for c in verifier {
		if !((c >= `A` && c <= `Z`) || (c >= `a` && c <= `z`) || (c >= `0` && c <= `9`)
			|| c == `-` || c == `_` || c == `.` || c == `~`) {
			return error('invalid code_verifier characters')
		}
	}
	return base64.url_encode(sha256.sum256(verifier.bytes()))
}

fn is_valid_s256_challenge(challenge string) bool {
	if challenge.len != 43 {
		return false
	}
	for c in challenge {
		if !((c >= `A` && c <= `Z`) || (c >= `a` && c <= `z`) || (c >= `0` && c <= `9`)
			|| c == `-` || c == `_`) {
			return false
		}
	}
	return true
}

fn verify_pkce_challenge(verifier string, challenge string) bool {
	if !is_valid_s256_challenge(challenge) {
		return false
	}
	computed := pkce_s256_challenge(verifier) or { return false }
	return subtle.constant_time_compare(computed.bytes(), challenge.bytes()) == 1
}

// validate_loopback_redirect_uri only allows http://127.0.0.1:<port>/callback
// or http://[::1]:<port>/callback with no userinfo, query or fragment.
fn validate_loopback_redirect_uri(raw string) !string {
	url := urllib.parse(raw) or { return error('invalid redirect_uri') }
	if url.scheme != 'http' {
		return error('redirect_uri must use http')
	}
	hostname := url.hostname().to_lower()
	if hostname != '127.0.0.1' && hostname != '::1' {
		return error('redirect_uri must target a loopback address')
	}
	port_str := url.port()
	if port_str == '' {
		return error('redirect_uri must include a port')
	}
	port := port_str.int()
	if port <= 0 || port > 65535 {
		return error('redirect_uri port is out of range')
	}
	if url.path != '/callback' {
		return error('redirect_uri path must be /callback')
	}
	if userinfo := url.user {
		if userinfo.username != '' || userinfo.password_set {
			return error('redirect_uri must not contain userinfo, query or fragment')
		}
	}
	if url.raw_query != '' || url.fragment != '' {
		return error('redirect_uri must not contain userinfo, query or fragment')
	}
	return raw
}

fn is_valid_client_state(state string) bool {
	if state.len < 1 || state.len > 128 {
		return false
	}
	for c in state {
		if c < `!` || c > `~` {
			return false
		}
	}
	return true
}

// is_same_origin_header compares an Origin or Referer value against the
// request Host and the configured root URL scheme.
fn is_same_origin_header(value string, host_header string, root_url string) bool {
	if value == '' || host_header == '' {
		return false
	}
	parsed := urllib.parse(value) or { return false }
	if parsed.scheme != 'http' && parsed.scheme != 'https' {
		return false
	}
	expected_host := host_header.trim_space().to_lower()
	if parsed.host.to_lower() != expected_host {
		return false
	}
	if root_url != '' {
		if root := urllib.parse(root_url) {
			if expected_host == root.host.to_lower() && parsed.scheme != root.scheme {
				return false
			}
		}
	}
	return true
}

fn api_json_error(mut ctx Context, status http.Status, msg string) veb.Result {
	ctx.res.set_status(status)
	return ctx.json({
		'error': msg
	})
}

fn api_rate_limit_error(mut ctx Context, retry_after i64) veb.Result {
	if retry_after > 0 {
		ctx.res.header.set(.retry_after, retry_after.str())
	}
	return api_json_error(mut ctx, .too_many_requests, 'too_many_requests')
}

fn api_require_auth(ctx &Context) ! {
	if ctx.cur_user.id == 0 {
		if ctx.bearer_auth_failed {
			return error('invalid or expired bearer token')
		}
		return error('authentication required')
	}
}

// api_require_publish_scope allows full cookie-session access and restricts
// bearer tokens to those carrying the `publish` scope.
fn api_require_publish_scope(ctx &Context) ! {
	api_require_auth(ctx)!
	if ctx.api_token_hash != '' && !api_token_has_scope(ctx.api_token_scopes, entity.api_token_scope_publish) {
		return error('token lacks publish scope')
	}
}

fn api_token_has_scope(scopes string, wanted string) bool {
	if wanted == '' {
		return false
	}
	for part in scopes.split(',') {
		if part.trim_space() == wanted {
			return true
		}
	}
	return false
}

fn (app &App) site_root_url(ctx &Context) string {
	root := app.config.root_url.trim_right('/')
	if root != '' {
		return root
	}
	host := ctx.req.header.get(.host) or { 'localhost:8080' }
	mut scheme := 'https'
	if host.starts_with('localhost') || host.starts_with('127.0.0.1') || host.starts_with('[::1]') {
		scheme = 'http'
	}
	return '${scheme}://${host}'
}

// issue_site_token creates a new opaque site token, persists only its hash and
// returns the plaintext token to the caller once.
fn (app &App) issue_site_token(user_id int) !string {
	plaintext := secure_random_hex(32)!
	now := time.now().unix()
	mut tokens := repo.api_tokens(app.db)
	tokens.issue(user_id, hash_token(plaintext), now, now + api_token_ttl_secs,
		entity.api_token_scope_publish)!
	return plaintext
}

fn (app &App) auth_api_token_middleware(mut ctx Context) bool {
	ctx.cur_user = User{}
	ctx.api_token_hash = ''
	ctx.api_token_scopes = ''
	ctx.bearer_auth_failed = false

	auth_header := ctx.req.header.get(.authorization) or { '' }
	if auth_header != '' {
		bearer := bearer_token_from_header(auth_header)
		if bearer == '' {
			ctx.bearer_auth_failed = true
			return true
		}
		now := time.now().unix()
		mut tokens := repo.api_tokens(app.db)
		if token := tokens.find_active_by_hash(hash_token(bearer), now) {
			if user := app.users().get_by_id(token.user_id) {
				if user.is_blocked {
					return true
				}
				tokens.touch_last_used(token.id, now) or {}
				ctx.cur_user = user
				ctx.api_token_hash = token.token_hash
				ctx.api_token_scopes = token.scopes
				return true
			}
		}
		ctx.bearer_auth_failed = true
		return true
	}

	app.auth_user(mut ctx)
	return true
}

// @['/api/auth/device/code'; post]
pub fn (app &App) api_device_code(mut ctx Context) veb.Result {
	now := time.now().unix()
	allowed, retry_after := app.device_code_limiter.allow(client_rate_limit_key(ctx), now,
		device_code_rate_limit, device_code_rate_window_secs)
	if !allowed {
		return api_rate_limit_error(mut ctx, retry_after)
	}
	device_code := secure_random_hex(32) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not create device code')
	}
	user_code := generate_user_code() or {
		return api_json_error(mut ctx, .internal_server_error, 'could not create user code')
	}
	mut device_auths := repo.device_auths(app.db)
	device_auths.create(DeviceAuth{
		device_code_hash: hash_token(device_code)
		user_code:        user_code
		status:           entity.device_status_pending
		created_at:       now
		expires_at:       now + device_code_ttl_secs
		interval_secs:    device_poll_interval
	}) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not create device code')
	}
	return ctx.json(DeviceCodeResponse{
		device_code:      device_code
		user_code:        user_code
		verification_uri: '${app.site_root_url(ctx)}/device'
		expires_in:       device_code_ttl_secs
		interval:         device_poll_interval
	})
}

// @['/api/auth/device/token']
pub fn (app &App) api_device_token(mut ctx Context) veb.Result {
	mut device_code := ctx.query['device_code'] or { '' }
	if device_code == '' {
		device_code = ctx.form['device_code'] or { '' }
	}
	if device_code == '' {
		return api_json_error(mut ctx, .bad_request, 'expired_token')
	}
	now := time.now().unix()
	allowed, retry_after := app.device_token_limiter.allow(client_rate_limit_key(ctx), now,
		device_token_rate_limit, device_token_rate_window_secs)
	if !allowed {
		return api_rate_limit_error(mut ctx, retry_after)
	}
	code_hash := hash_token(device_code)
	poll_allowed, poll_retry_after := app.device_poll_limiter.allow(code_hash, now,
		device_code_max_polls, device_code_ttl_secs)
	if !poll_allowed {
		return api_rate_limit_error(mut ctx, poll_retry_after)
	}
	mut device_auths := repo.device_auths(app.db)
	rec := device_auths.find_by_code_hash(code_hash) or {
		return api_json_error(mut ctx, .bad_request, 'expired_token')
	}
	err_code, interval := device_poll_outcome(rec, now)
	if err_code != '' {
		if err_code == 'slow_down' {
			ctx.res.set_status(.bad_request)
			return ctx.json(SlowDownResponse{
				error:    'slow_down'
				interval: interval
			})
		}
		return api_json_error(mut ctx, .bad_request, err_code)
	}
	// Atomically consume the approved record so the site token is returned once.
	pending_token := device_auths.consume_approved(rec.device_code_hash) or {
		return api_json_error(mut ctx, .bad_request, 'expired_token')
	}
	mut expires_in := i64(api_token_ttl_secs)
	mut tokens := repo.api_tokens(app.db)
	if tok := tokens.find_active_by_hash(hash_token(pending_token), now) {
		expires_in = tok.expires_at - now
	}
	return ctx.json(DeviceTokenResponse{
		access_token: pending_token
		token_type:   'bearer'
		expires_in:   expires_in
	})
}

// @['/api/auth/cli/authorize']
pub fn (app &App) api_cli_authorize(mut ctx Context) veb.Result {
	redirect_uri := validate_loopback_redirect_uri(ctx.query['redirect_uri'] or { '' }) or {
		return api_json_error(mut ctx, .bad_request, 'invalid redirect_uri')
	}
	code_challenge := ctx.query['code_challenge'] or { '' }
	if !is_valid_s256_challenge(code_challenge) {
		return api_json_error(mut ctx, .bad_request, 'invalid code_challenge')
	}
	client_state := ctx.query['state'] or { '' }
	if !is_valid_client_state(client_state) {
		return api_json_error(mut ctx, .bad_request, 'invalid state')
	}
	site_state := secure_random_hex(32) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not start authorization')
	}
	now := time.now().unix()
	mut cli_auths := repo.cli_auths(app.db)
	cli_auths.create(CliAuth{
		site_state_hash: hash_token(site_state)
		redirect_uri:    redirect_uri
		code_challenge:  code_challenge
		client_state:    client_state
		created_at:      now
		expires_at:      now + cli_auth_ttl_secs
	}) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not start authorization')
	}
	return ctx.redirect(github_cli_authorize_url(app.config.gh.client_id, site_state,
		code_challenge))
}

fn github_cli_authorize_url(client_id string, site_state string, code_challenge string) string {
	return 'https://github.com/login/oauth/authorize?response_type=code&client_id=${urllib.query_escape(client_id)}&scope=${github_oauth_scope}&state=${urllib.query_escape(site_state)}&code_challenge=${urllib.query_escape(code_challenge)}&code_challenge_method=S256'
}

// @['/api/auth/cli/callback']
pub fn (app &App) api_cli_callback(mut ctx Context) veb.Result {
	code := ctx.query['code'] or { '' }
	state := ctx.query['state'] or { '' }
	if code == '' || state == '' {
		return api_json_error(mut ctx, .bad_request, 'invalid_request')
	}
	mut cli_auths := repo.cli_auths(app.db)
	rec := cli_auths.mark_callback_seen(hash_token(state), time.now().unix()) or {
		return api_json_error(mut ctx, .bad_request, 'invalid_state')
	}
	validated_uri := validate_loopback_redirect_uri(rec.redirect_uri) or {
		return api_json_error(mut ctx, .bad_request, 'invalid redirect_uri')
	}
	target := '${validated_uri}?code=${urllib.query_escape(code)}&state=${urllib.query_escape(rec.client_state)}'
	return ctx.redirect(target)
}

fn exchange_github_oauth_code(code string, code_verifier string, client_id string, client_secret string) !GitHubTokenResult {
	mut header := http.new_header(key: .content_type, value: 'application/x-www-form-urlencoded')
	header.set(.accept, 'application/json')
	resp := http.fetch(
		method: .post
		url:    github_oauth_token_url
		header: header
		data:   http.url_encode_form_data({
			'client_id':     client_id
			'client_secret': client_secret
			'code':          code
			'code_verifier': code_verifier
		})
	)!
	if resp.status_code != 200 {
		return error('GitHub token exchange failed with status ${resp.status_code}')
	}
	return parse_github_token_response(resp.body)!
}

// @['/api/auth/cli/token'; post]
pub fn (app &App) api_cli_token(mut ctx Context) veb.Result {
	code := ctx.form['code'] or { '' }
	code_verifier := ctx.form['code_verifier'] or { '' }
	redirect_uri := validate_loopback_redirect_uri(ctx.form['redirect_uri'] or { '' }) or {
		return api_json_error(mut ctx, .bad_request, 'invalid redirect_uri')
	}
	if code == '' {
		return api_json_error(mut ctx, .bad_request, 'invalid_request')
	}
	if (pkce_s256_challenge(code_verifier) or { '' }) == '' {
		return api_json_error(mut ctx, .bad_request, 'invalid_request')
	}
	now := time.now().unix()
	mut cli_auths := repo.cli_auths(app.db)
	mut matched := CliAuth{}
	for candidate in cli_auths.find_pending_for_token(redirect_uri, now) {
		if verify_pkce_challenge(code_verifier, candidate.code_challenge) {
			matched = candidate
			break
		}
	}
	if matched.id == 0 {
		return api_json_error(mut ctx, .bad_request, 'invalid_grant')
	}
	consumed := cli_auths.consume(matched.id, now) or { false }
	if !consumed {
		return api_json_error(mut ctx, .bad_request, 'invalid_grant')
	}
	gh_tokens := exchange_github_oauth_code(code, code_verifier, app.config.gh.client_id,
		app.config.gh.secret) or {
		return api_json_error(mut ctx, .unauthorized, 'github token exchange failed')
	}
	user := app.upsert_github_oauth_user(gh_tokens.access_token, gh_tokens.refresh_token,
		gh_tokens.expires_in) or {
		return api_json_error(mut ctx, .unauthorized, 'github authentication failed')
	}
	site_token := app.issue_site_token(user.id) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not issue token')
	}
	return ctx.json(SiteTokenResponse{
		access_token: site_token
		token_type:   'bearer'
		username:     user.username
	})
}

// @['/api/auth/github-token'; post]
pub fn (app &App) api_github_token(mut ctx Context) veb.Result {
	mut gh_token := bearer_token_from_header(ctx.req.header.get(.authorization) or { '' })
	if gh_token == '' {
		gh_token = ctx.form['token'] or { '' }
	}
	if gh_token == '' {
		return api_json_error(mut ctx, .unauthorized, 'missing GitHub token')
	}
	user := app.upsert_github_user(gh_token) or {
		return api_json_error(mut ctx, .unauthorized, 'invalid GitHub token')
	}
	site_token := app.issue_site_token(user.id) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not issue token')
	}
	return ctx.json(SiteTokenResponse{
		access_token: site_token
		token_type:   'bearer'
		username:     user.username
	})
}

// @['/api/me']
pub fn (app &App) api_me(mut ctx Context) veb.Result {
	api_require_auth(ctx) or { return api_json_error(mut ctx, .unauthorized, err.msg()) }
	return ctx.json(MeResponse{
		id:       ctx.cur_user.id
		username: ctx.cur_user.username
		is_admin: ctx.cur_user.is_admin
	})
}

// @['/api/tokens/current'; delete]
pub fn (app &App) api_revoke_current_token(mut ctx Context) veb.Result {
	api_require_auth(ctx) or { return api_json_error(mut ctx, .unauthorized, err.msg()) }
	if ctx.api_token_hash == '' {
		return api_json_error(mut ctx, .unauthorized, 'bearer token required')
	}
	mut tokens := repo.api_tokens(app.db)
	tokens.revoke_by_hash(ctx.api_token_hash, time.now().unix()) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not revoke token')
	}
	return ctx.json({
		'ok': true
	})
}

// @['/api/repos/:owner/:repo/access']
pub fn (app &App) api_repo_access(mut ctx Context, owner string, repo_name string) veb.Result {
	api_require_publish_scope(ctx) or {
		if err.msg() == 'token lacks publish scope' {
			return api_json_error(mut ctx, .forbidden, err.msg())
		}
		return api_json_error(mut ctx, .unauthorized, err.msg())
	}
	user := app.users().get_by_id(ctx.cur_user.id) or {
		return api_json_error(mut ctx, .unauthorized, 'authentication required')
	}
	url := '${github_api_base_url}/repos/${urllib.path_escape(owner)}/${urllib.path_escape(repo_name)}'
	mut status, mut body := app.github_api_get_with_refresh(url, user)
	mut push := false
	if status == 200 {
		push, status = pkgusecase.github_push_permission_from_body(body)
	}
	match status {
		200 {
			return ctx.json({
				'push': push
			})
		}
		404 {
			return api_json_error(mut ctx, .not_found, 'repository not found')
		}
		401, 403 {
			return api_json_error(mut ctx, .forbidden, 'GitHub access denied')
		}
		else {
			return api_json_error(mut ctx, .bad_gateway, 'GitHub request failed')
		}
	}
}
