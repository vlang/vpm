module main

import crypto.subtle
import net.http
import net.urllib
import json2
import veb
import entity { User }
import repo

struct GitHubUser {
	login string
}

struct GitHubOrg {
	login string
}

struct GitHubAccessTokenResponse {
	access_token      string
	error             string
	error_description string
}

const orgs_per_page = 100
// Number of random bytes in the session secret of a user, which is stored in hexadecimal.
const session_secret_bytes = 32
const oauth_state_cookie = 'oauth_state'
const oauth_state_ttl_secs = 10 * 60

fn (app &App) fetch_all_user_org_names(token string) ![]string {
	mut names := []string{}
	mut page := 1
	for {
		resp := app.fetch(http.FetchConfig{
			url:    'https://api.github.com/user/orgs?per_page=${orgs_per_page}&page=${page}'
			method: .get
			header: http.new_header(key: .authorization, value: 'token ${token}')
		})!

		if resp.status_code != 200 {
			return error('GitHub returned status ${resp.status_code} while fetching organizations')
		}

		gh_orgs := json2.decode[[]GitHubOrg](resp.body)!
		for org in gh_orgs {
			names << org.login
		}

		if gh_orgs.len < orgs_per_page {
			break
		}
		page++
	}
	return names
}

fn extract_github_access_token(body string) !string {
	trimmed_body := body.trim_space()
	if trimmed_body == '' {
		return error('GitHub OAuth response was empty')
	}
	if trimmed_body.starts_with('{') {
		token_resp := json2.decode[GitHubAccessTokenResponse](trimmed_body)!
		if token_resp.access_token != '' {
			return token_resp.access_token
		}
		if token_resp.error_description != '' {
			return error(token_resp.error_description)
		}
		if token_resp.error != '' {
			return error(token_resp.error)
		}
		return error('GitHub OAuth response did not include access_token')
	}

	values := urllib.parse_query(trimmed_body)!
	if token := values.get('access_token') {
		if token != '' {
			return token
		}
	}
	if err_description := values.get('error_description') {
		if err_description != '' {
			return error(err_description)
		}
	}
	if err_name := values.get('error') {
		if err_name != '' {
			return error(err_name)
		}
	}
	return error('GitHub OAuth response did not include access_token')
}

// cookie returns a session cookie with the attributes that all cookies of this site use.
// A negative `max_age` deletes the cookie.
fn (app &App) cookie(name string, value string, max_age int) http.Cookie {
	return http.Cookie{
		name:      name
		value:     value
		path:      '/'
		max_age:   max_age
		secure:    app.config.root_url.starts_with('https://')
		http_only: true
		same_site: .same_site_lax_mode
	}
}

// login sends the browser to GitHub with a random state, which `oauth_cb` compares with the
// cookie, so that another site cannot log the browser in to an account of its choice.
@['/login']
fn (app &App) login(mut ctx Context) veb.Result {
	state := secure_random_hex(32) or {
		println('failed to create GitHub OAuth state: ${err}')
		return ctx.redirect('/')
	}
	ctx.set_cookie(app.cookie(oauth_state_cookie, state, oauth_state_ttl_secs))
	return ctx.redirect('https://github.com/login/oauth/authorize?response_type=code&client_id=${app.config.gh.client_id}&scope=read:org&state=${state}')
}

fn extract_github_oauth_code(raw_url string) !string {
	mut query := raw_url
	if question_mark_idx := raw_url.index('?') {
		query = raw_url[question_mark_idx + 1..]
	}
	values := urllib.parse_query(query)!
	code := values.get('code') or { return error('GitHub OAuth callback did not include code') }
	if code == '' {
		return error('GitHub OAuth callback code was empty')
	}
	return code
}

fn (app &App) oauth_cb(mut ctx Context) veb.Result {
	state := ctx.get_cookie(oauth_state_cookie) or { '' }
	if state == '' || subtle.constant_time_compare(state.bytes(), ctx.query['state'].bytes()) != 1 {
		println('GitHub OAuth state mismatch')
		return ctx.redirect('/')
	}
	ctx.set_cookie(app.cookie(oauth_state_cookie, '', -1))
	code := extract_github_oauth_code(ctx.req.url) or {
		println('failed to get GitHub OAuth code: ${err}')
		return ctx.redirect('/')
	}

	resp := app.fetch(http.FetchConfig{
		url:    'https://github.com/login/oauth/access_token'
		method: .post
		header: http.new_header(key: .content_type, value: 'application/x-www-form-urlencoded')
		data:   http.url_encode_form_data({
			'client_id':     app.config.gh.client_id
			'client_secret': app.config.gh.secret
			'code':          code
		})
	}) or { return ctx.redirect('/') }
	token := extract_github_access_token(resp.body) or {
		println('failed to get GitHub access token: ${err}')
		return ctx.redirect('/')
	}
	user_js := app.fetch(http.FetchConfig{
		url:    'https://api.github.com/user'
		method: .get
		header: http.new_header(key: .authorization, value: 'token ${token}')
	}) or {
		println('failed to fetch GitHub user: ${err}')
		return ctx.redirect('/')
	}
	if user_js.status_code != 200 {
		println('GitHub returned status ${user_js.status_code} while fetching user')
		return ctx.redirect('/')
	}
	gh_user := json2.decode[GitHubUser](user_js.body) or {
		println('cant decode')
		return ctx.redirect('/')
	}
	login := gh_user.login.replace(' ', '')
	if login.len < 2 {
		return ctx.redirect('/new')
	}
	println('login =${login}')
	mut random_id := secure_random_hex(session_secret_bytes) or {
		println('failed to create a session secret: ${err}')
		return ctx.redirect('/')
	}
	user := User{
		username:  login
		random_id: random_id
	}
	sql app.db {
		insert user into User
	} or {
		// can already exist, do nothing
	}
	// Fetch the newly created or existing user through UsersRepo and set the
	// authentication cookies. Using the repository keeps this lookup consistent with the ORM's
	// lowercase `user` table name and avoids relying on a raw, incorrectly quoted `"User"` query.
	existing_user := app.users().get_by_name(login) or {
		panic('user was just inserted but could not be found by username: ${login}')
	}
	user_id := existing_user.id
	users_repo := repo.users(app.db, app.config.auth.token_key)
	if existing_user.random_id.len == random_id.len {
		// All browsers of a user share one session secret.
		random_id = existing_user.random_id
	} else {
		// Replace a secret that an older version created with a predictable generator.
		users_repo.update_random_id(user_id, random_id) or {
			println('failed to replace the session secret, aborting login: ${err}')
			return ctx.redirect('/')
		}
	}
	// Store the GitHub token for repository level permission checks during package creation and updates.
	users_repo.update_github_token(user_id, token) or {
		println('failed to save github token, aborting login: ${err}')
		return ctx.redirect('/')
	}
	// Refresh cached organization memberships without clearing them on a transient GitHub failure.
	// Package operations still require a live repository permission check.
	mut orgs_repo := repo.organizations(app.db)
	if org_names := app.fetch_all_user_org_names(token) {
		orgs_repo.save_user_organizations(user_id, org_names) or {
			println('failed to save orgs, aborting login: ${err}')
			return ctx.redirect('/')
		}
	} else {
		println('failed to fetch orgs, keeping existing memberships this login: ${err}')
	}

	ctx.set_cookie(app.cookie('id', user_id.str(), 0))
	ctx.set_cookie(app.cookie('q', random_id, 0))
	if _ := ctx.get_cookie(device_user_code_cookie) {
		return ctx.redirect('/device')
	}
	println('redirecting to /new')
	return ctx.redirect('/new')
}

fn (app &App) auth_user(mut ctx Context) {
	id_cookie := ctx.get_cookie('id') or { return }
	id := id_cookie.int()
	q_cookie := ctx.get_cookie('q') or { return }
	random_id := q_cookie.trim_space()

	ctx.cur_user = User{}
	if id != 0 {
		// App has the DB connection
		cur_user := app.users().get(id, random_id) or { return }
		if cur_user.is_blocked {
			return
		}
		ctx.cur_user = cur_user
	}
}

pub fn (app &App) auth_middleware(mut ctx Context) bool {
	app.auth_user(mut ctx)
	return true
}

/*
// @[markused]
fn (mut app App) auth() {
	id_cookie := app.get_cookie('id') or { return }
	id := id_cookie.int()
	q_cookie := app.get_cookie('q') or {
		log.info().msg('failed to get q cookie.')
		return
	}
	random_id := q_cookie.trim_space()

	log.info()
		.add('sid', id_cookie)
		.add('id', id)
		.add('len', random_id.len)
		.add('qq', random_id)
		.msg('auth')

	ctx.cur_user = User{}
	if id != 0 {
		cur_user := app.users().get(id, random_id) or { return }
		ctx.cur_user = cur_user
	}
}
*/

fn (app &App) login_link() string {
	return '/login'
}

fn github_oauth_app_access_link(client_id string) string {
	return 'https://github.com/settings/connections/applications/${client_id}'
}

fn (app &App) github_oauth_app_access_link() string {
	return github_oauth_app_access_link(app.config.gh.client_id)
}
