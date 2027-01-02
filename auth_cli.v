module main

import crypto.rand as crand
import crypto.sha256
import encoding.hex
import entity { ApiToken, DeviceAuth, User }
import net.http
import repo
import time
import usecase.package
import veb

const api_token_ttl_secs = 30 * 24 * 60 * 60
const device_code_ttl_secs = 15 * 60
const device_poll_interval = 5
// Twice the number of polls that a client can make at the advertised interval.
const device_max_polls = 2 * device_code_ttl_secs / device_poll_interval
const user_code_alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'

struct DeviceCodeResponse {
	device_code      string
	user_code        string
	verification_uri string
	expires_in       int
	interval         int
}

struct DeviceTokenResponse {
	access_token string
	token_type   string
	username     string
	expires_in   int
}

struct MeResponse {
	id       int
	username string
	is_admin bool
}

fn secure_random_hex(byte_count int) !string {
	return hex.encode(crand.bytes(byte_count)!)
}

fn hash_token(token string) string {
	return sha256.hexhash(token)
}

fn bearer_token_from_header(header_value string) string {
	scheme, token := header_value.trim_space().split_once(' ') or { return '' }
	if scheme.to_lower() != 'bearer' {
		return ''
	}
	return token.trim_space()
}

fn generate_user_code() !string {
	mut code := []u8{len: 8}
	for i in 0 .. code.len {
		code[i] = user_code_alphabet[int(crand.int_u64(u64(user_code_alphabet.len))!)]
	}
	return '${code[..4].bytestr()}-${code[4..].bytestr()}'
}

// normalize_user_code accepts lowercase letters, and spaces or hyphens anywhere. It returns the
// canonical `ABCD-EFGH` form, or '' if the code is not valid.
fn normalize_user_code(raw string) string {
	code := raw.to_upper().replace('-', '').replace(' ', '')
	if code.len != 8 || !code.contains_only(user_code_alphabet) {
		return ''
	}
	return '${code[..4]}-${code[4..]}'
}

// device_poll_error returns the OAuth device flow error for a poll at `now`, or '' if the
// request was approved.
fn device_poll_error(rec DeviceAuth, now i64) string {
	if rec.expires_at <= now {
		return 'expired_token'
	}
	return match rec.status {
		entity.device_status_approved {
			''
		}
		entity.device_status_pending {
			if now - rec.last_polled_at < device_poll_interval {
				'slow_down'
			} else {
				'authorization_pending'
			}
		}
		else {
			'expired_token'
		}
	}
}

fn api_json_error(mut ctx Context, status http.Status, msg string) veb.Result {
	ctx.res.set_status(status)
	return ctx.json({
		'error': msg
	})
}

fn api_rate_limit_error(mut ctx Context, retry_after i64) veb.Result {
	ctx.res.header.set(.retry_after, retry_after.str())
	return api_json_error(mut ctx, .too_many_requests, 'too_many_requests')
}

fn api_auth_error(mut ctx Context, err IError) veb.Result {
	return api_json_error(mut ctx, http.status_from_int(err.code()), err.msg())
}

// api_auth authenticates an API request with its bearer token or, if it has no Authorization
// header, with the cookie session. `scope` is the scope that a bearer token needs, or ''.
// Only the handlers that call it accept bearer tokens; everything else needs a cookie session.
fn (app &App) api_auth(mut ctx Context, scope string) ! {
	header := ctx.req.header.get(.authorization) or {
		if !ctx.is_logged_in() {
			return error_with_code('authentication required', int(http.Status.unauthorized))
		}
		return
	}
	ctx.cur_user = User{}
	token := repo.api_tokens(app.db).find(hash_token(bearer_token_from_header(header)),
		time.now().unix()) or {
		return error_with_code('invalid or expired bearer token', int(http.Status.unauthorized))
	}
	user := app.users().get_by_id(token.user_id) or {
		return error_with_code('invalid or expired bearer token', int(http.Status.unauthorized))
	}
	if user.is_blocked {
		return error_with_code('this account is blocked', int(http.Status.forbidden))
	}
	if scope != '' && !token.has_scope(scope) {
		return error_with_code('token lacks ${scope} scope', int(http.Status.forbidden))
	}
	ctx.cur_user = user
	ctx.api_token_hash = token.token_hash
}

// issue_site_token returns a new site token. Only its hash is stored.
fn (app &App) issue_site_token(user_id int) !string {
	token := secure_random_hex(32)!
	now := time.now().unix()
	repo.api_tokens(app.db).create(ApiToken{
		user_id:    user_id
		token_hash: hash_token(token)
		created_at: now
		expires_at: now + api_token_ttl_secs
		scopes:     entity.api_token_scope_publish
	})!
	return token
}

// api_device_code starts a device login.
@['/api/auth/device/code'; post]
pub fn (mut app App) api_device_code(mut ctx Context) veb.Result {
	now := time.now().unix()
	retry_after := app.device_code_limiter.allow(ctx.ip(), now)
	if retry_after > 0 {
		return api_rate_limit_error(mut ctx, retry_after)
	}
	device_code, user_code := app.create_device_auth(now) or {
		println('failed to create a device code: ${err}')
		return api_json_error(mut ctx, .internal_server_error, 'could not create device code')
	}
	return ctx.json(DeviceCodeResponse{
		device_code:      device_code
		user_code:        user_code
		verification_uri: '${app.config.root_url.trim_right('/')}/device'
		expires_in:       device_code_ttl_secs
		interval:         device_poll_interval
	})
}

fn (app &App) create_device_auth(now i64) !(string, string) {
	device_code := secure_random_hex(32)!
	user_code := generate_user_code()!
	repo.device_auths(app.db).create(hash_token(device_code), user_code, now,
		now + device_code_ttl_secs)!
	return device_code, user_code
}

// api_device_token answers a polling client, and issues its site token once after the approval.
@['/api/auth/device/token']
pub fn (mut app App) api_device_token(mut ctx Context) veb.Result {
	now := time.now().unix()
	code_hash := hash_token(ctx.query['device_code'])
	mut device_auths := repo.device_auths(app.db)
	rec := device_auths.find(code_hash) or {
		return api_json_error(mut ctx, .bad_request, 'expired_token')
	}
	retry_after := app.device_poll_limiter.allow(code_hash, now)
	if retry_after > 0 {
		return api_rate_limit_error(mut ctx, retry_after)
	}
	device_auths.record_poll(rec.id, now) or { println('failed to record a device poll: ${err}') }
	poll_error := device_poll_error(rec, now)
	if poll_error != '' {
		return api_json_error(mut ctx, .bad_request, poll_error)
	}
	user_id := device_auths.consume(code_hash, now) or {
		println('failed to consume a device code: ${err}')
		return api_json_error(mut ctx, .internal_server_error, 'could not issue token')
	}
	if user_id == 0 {
		return api_json_error(mut ctx, .bad_request, 'expired_token')
	}
	user := app.users().get_by_id(user_id) or {
		return api_json_error(mut ctx, .bad_request, 'access_denied')
	}
	if user.is_blocked {
		return api_json_error(mut ctx, .bad_request, 'access_denied')
	}
	token := app.issue_site_token(user.id) or {
		println('failed to issue a site token: ${err}')
		return api_json_error(mut ctx, .internal_server_error, 'could not issue token')
	}
	ctx.res.header.set(.cache_control, 'no-store')
	return ctx.json(DeviceTokenResponse{
		access_token: token
		token_type:   'bearer'
		username:     user.username
		expires_in:   api_token_ttl_secs
	})
}

// api_me returns the authenticated user.
@['/api/me']
pub fn (app &App) api_me(mut ctx Context) veb.Result {
	app.api_auth(mut ctx, '') or { return api_auth_error(mut ctx, err) }
	return ctx.json(MeResponse{
		id:       ctx.cur_user.id
		username: ctx.cur_user.username
		is_admin: ctx.cur_user.is_admin
	})
}

// api_revoke_current_token revokes the bearer token that authenticates the request.
@['/api/tokens/current'; delete]
pub fn (app &App) api_revoke_current_token(mut ctx Context) veb.Result {
	app.api_auth(mut ctx, '') or { return api_auth_error(mut ctx, err) }
	if ctx.api_token_hash == '' {
		return api_json_error(mut ctx, .unauthorized, 'bearer token required')
	}
	repo.api_tokens(app.db).revoke(ctx.api_token_hash) or {
		println('failed to revoke a site token: ${err}')
		return api_json_error(mut ctx, .internal_server_error, 'could not revoke token')
	}
	return ctx.json({
		'ok': true
	})
}

// api_repo_access reports whether the user can push to a GitHub repository.
@['/api/repos/:owner/:repo_name/access']
pub fn (app &App) api_repo_access(mut ctx Context, owner string, repo_name string) veb.Result {
	app.api_auth(mut ctx, entity.api_token_scope_publish) or { return api_auth_error(mut ctx, err) }
	push, status := app.packages().repo_push_access(ctx.cur_user.github_token, owner, repo_name) or {
		return api_json_error(mut ctx, .bad_gateway, 'GitHub request failed')
	}
	return match status {
		200 {
			ctx.json({
				'push': push
			})
		}
		401 {
			api_json_error(mut ctx, .forbidden, package.login_again_message)
		}
		403 {
			api_json_error(mut ctx, .forbidden, 'GitHub access denied')
		}
		404 {
			api_json_error(mut ctx, .not_found, 'repository not found')
		}
		else {
			api_json_error(mut ctx, .bad_gateway, 'GitHub request failed')
		}
	}
}
