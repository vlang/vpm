module main

import crypto.subtle
import entity
import net.http
import net.urllib
import repo
import time
import veb

fn verify_device_csrf(ctx &Context, root_url string) ! {
	host := ctx.req.header.get(.host) or { '' }
	origin := ctx.get_custom_header('Origin') or { '' }
	referer := ctx.get_custom_header('Referer') or { '' }
	if origin != '' {
		if !is_same_origin_header(origin, host, root_url) {
			return error('cross-origin request rejected')
		}
	} else if referer != '' {
		if !is_same_origin_header(referer, host, root_url) {
			return error('cross-origin request rejected')
		}
	}
	cookie_token := ctx.get_cookie('device_csrf') or { '' }
	form_token := ctx.form['csrf_token'] or { '' }
	if cookie_token.len == 0 || form_token.len == 0
		|| subtle.constant_time_compare(cookie_token.bytes(), form_token.bytes()) != 1 {
		return error('invalid csrf token')
	}
}

// @['/device']
pub fn (app &App) device_page(mut ctx Context) veb.Result {
	ctx.title = 'Authorize CLI | vpm'
	mut raw_code := ctx.query['user_code'] or { '' }
	if raw_code == '' {
		raw_code = ctx.get_cookie('device_user_code') or { '' }
	}
	user_code := normalize_user_code(raw_code)
	mut csrf_token := ctx.get_cookie('device_csrf') or { '' }
	if csrf_token.len == 0 {
		csrf_token = secure_random_hex(16) or {
			return api_json_error(mut ctx, .internal_server_error, 'could not start session')
		}
		ctx.set_cookie(
			name:      'device_csrf'
			value:     csrf_token
			path:      '/'
			http_only: true
			same_site: http.SameSite.same_site_lax_mode
		)
	}
	if user_code != '' {
		ctx.set_cookie(
			name:      'device_user_code'
			value:     user_code
			path:      '/'
			http_only: true
			same_site: http.SameSite.same_site_lax_mode
		)
	}

	device_error := ctx.query['error'] or { '' }
	mut device_approved := ctx.query['approved'] == '1'
	mut device_status := ''
	if user_code != '' {
		mut device_auths := repo.device_auths(app.db)
		if rec := device_auths.find_by_user_code(user_code) {
			device_status = rec.status
			if rec.status == entity.device_status_pending && rec.expires_at <= time.now().unix() {
				device_status = 'expired'
			}
			device_approved = device_approved || rec.status == entity.device_status_approved
		}
	}
	login_url := app.login_link_for_device(user_code)
	body := $tmpl('./templates/device.html')
	return ctx.html(body)
}

// @['/device/authorize'; post]
pub fn (app &App) device_authorize(mut ctx Context) veb.Result {
	verify_device_csrf(ctx, app.config.root_url) or {
		return api_json_error(mut ctx, .forbidden, 'invalid request origin or csrf token')
	}
	if !ctx.is_logged_in() {
		return api_json_error(mut ctx, .unauthorized, 'login required')
	}
	mut raw_code := ctx.form['user_code'] or { '' }
	if raw_code == '' {
		raw_code = ctx.query['user_code'] or { '' }
	}
	user_code := normalize_user_code(raw_code)
	if user_code == '' {
		return api_json_error(mut ctx, .bad_request, 'invalid user code')
	}
	now := time.now().unix()
	mut device_auths := repo.device_auths(app.db)
	rec := device_auths.find_by_user_code(user_code) or {
		return api_json_error(mut ctx, .bad_request, 'unknown or expired user code')
	}
	if rec.status != entity.device_status_pending || now >= rec.expires_at {
		return api_json_error(mut ctx, .bad_request, 'unknown or expired user code')
	}
	site_token := app.issue_site_token(ctx.cur_user.id) or {
		return api_json_error(mut ctx, .internal_server_error, 'could not issue token')
	}
	approved := device_auths.approve(user_code, ctx.cur_user.id, site_token, now) or {
		mut tokens := repo.api_tokens(app.db)
		tokens.revoke_by_hash(hash_token(site_token), now) or {}
		return api_json_error(mut ctx, .internal_server_error, 'could not approve device')
	}
	if !approved {
		mut tokens := repo.api_tokens(app.db)
		tokens.revoke_by_hash(hash_token(site_token), now) or {}
		return api_json_error(mut ctx, .conflict, 'device code already authorized')
	}
	ctx.set_cookie(
		name:    'device_user_code'
		value:   ''
		max_age: -1
	)
	return ctx.redirect('/device?user_code=${urllib.query_escape(user_code)}&approved=1')
}
