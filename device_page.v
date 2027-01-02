module main

import crypto.subtle
import entity { User }
import repo
import time
import veb

// Set while a browser that opened the device page logs in with GitHub. It holds the user code,
// if the page was opened with one.
const device_user_code_cookie = 'device_user_code'

// device_csrf_token binds the approval form to the cookie session of the user.
fn device_csrf_token(user User) string {
	return hash_token('device:${user.id}:${user.random_id}')
}

// device shows the form that approves a device code.
@['/device']
pub fn (app &App) device(mut ctx Context) veb.Result {
	ctx.title = 'Authorize a command line client | vpm'
	raw_code := ctx.form['user_code'] or {
		ctx.query['user_code'] or { ctx.get_cookie(device_user_code_cookie) or { '' } }
	}
	user_code := normalize_user_code(raw_code)
	if !ctx.is_logged_in() {
		ctx.set_cookie(app.cookie(device_user_code_cookie, user_code, device_code_ttl_secs))
	}
	csrf_token := device_csrf_token(ctx.cur_user)
	return $veb.html()
}

// device_authorize approves a device code for the user of the cookie session.
@['/device/authorize'; post]
pub fn (mut app App) device_authorize(mut ctx Context) veb.Result {
	if !ctx.is_logged_in() {
		ctx.res.set_status(.unauthorized)
		return app.device(mut ctx)
	}
	if subtle.constant_time_compare(ctx.form['csrf_token'].bytes(),
		device_csrf_token(ctx.cur_user).bytes()) != 1 {
		ctx.res.set_status(.forbidden)
		ctx.error('This form has expired. Please try again.')
		return app.device(mut ctx)
	}
	now := time.now().unix()
	retry_after := app.device_approve_limiter.allow(ctx.cur_user.id.str(), now)
	if retry_after > 0 {
		ctx.res.set_status(.too_many_requests)
		ctx.res.header.set(.retry_after, retry_after.str())
		ctx.error('Too many attempts. Please try again later.')
		return app.device(mut ctx)
	}
	mut device_auths := repo.device_auths(app.db)
	ctx.device_approved = device_auths.approve(normalize_user_code(ctx.form['user_code']),
		ctx.cur_user.id, now) or {
		println('failed to approve a device code: ${err}')
		ctx.res.set_status(.internal_server_error)
		ctx.error('Could not approve this code. Please try again.')
		return app.device(mut ctx)
	}
	if !ctx.device_approved {
		ctx.res.set_status(.bad_request)
		ctx.error('This code is unknown, expired or already used.')
		return app.device(mut ctx)
	}
	ctx.set_cookie(app.cookie(device_user_code_cookie, '', -1))
	return app.device(mut ctx)
}
