module main

import rand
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

const random = 'qwertyuiopasdfghjklzxcvbnmQWERTYUIOPASDFGHJKLZXCVBNM1234567890'

fn random_string(len int) string {
	mut buf := [`0`].repeat(len)
	for i := 0; i < len; i++ {
		idx := rand.intn(random.len) or { 0 }
		buf[i] = random[idx]
	}
	return buf.str()
}

const orgs_per_page = 100

fn github_org_names_from_body(body string) ![]string {
	gh_orgs := json2.decode[[]GitHubOrg](body)!
	mut names := []string{cap: gh_orgs.len}
	for org in gh_orgs {
		names << org.login
	}
	return names
}

// fetch_all_user_org_names loads organization memberships using a stored user
// token, refreshing it on expiry or a GitHub 401.
fn (app &App) fetch_all_user_org_names(user User) ![]string {
	mut names := []string{}
	mut page := 1
	for {
		url := '${github_api_base_url}/user/orgs?per_page=${orgs_per_page}&page=${page}'
		status, body := app.github_api_get_with_refresh(url, user)
		if status != 200 {
			return error('GitHub returned status ${status} while fetching organizations')
		}
		orgs := github_org_names_from_body(body)!
		names << orgs
		if orgs.len < orgs_per_page {
			break
		}
		page++
	}
	return names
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

// upsert_github_user validates an incoming caller-owned GitHub token (PAT or
// OAuth access token), creates or loads the matching VPM user, stores the token
// encrypted at rest, and refreshes cached organization memberships.
fn (app &App) upsert_github_user(token string) !User {
	return app.store_github_user_token(token, '', 0)
}

// upsert_github_oauth_user stores an OAuth access token together with its
// refresh token and expires_in-derived expiry.
fn (app &App) upsert_github_oauth_user(token string, refresh_token string, expires_in i64) !User {
	return app.store_github_user_token(token, refresh_token, expires_in)
}

fn (app &App) store_github_user_token(token string, refresh_token string, expires_in i64) !User {
	if token == '' {
		return error('empty GitHub token')
	}
	user_js := http.fetch(
		url:    '${github_api_base_url}/user'
		method: .get
		header: http.new_header(key: .authorization, value: 'token ${token}')
	)!
	if user_js.status_code != 200 {
		return error('GitHub returned status ${user_js.status_code} while fetching user')
	}
	gh_user := json2.decode[GitHubUser](user_js.body)!
	login := gh_user.login.replace(' ', '')
	if login.len < 2 {
		return error('GitHub login is missing')
	}
	user := User{
		username:  login
		random_id: random_string(20)
	}
	sql app.db {
		insert user into User
	} or {
		// can already exist, do nothing
	}
	// Fetch the newly created or existing user through UsersRepo so the lookup
	// uses the ORM's lowercase `user` table name.
	existing_user := app.users().get_by_name(login) or {
		return error('user could not be found after GitHub login: ${login}')
	}
	user_id := existing_user.id
	app.store_github_oauth_tokens(user_id, GitHubTokenResult{
		access_token:  token
		refresh_token: refresh_token
		expires_in:    expires_in
	})!
	// Refresh cached organization memberships without clearing them on a transient GitHub failure.
	// Package operations still require a live repository permission check.
	mut orgs_repo := repo.organizations(app.db)
	saved_user := app.users().get_by_id(user_id) or { existing_user }
	if org_names := app.fetch_all_user_org_names(saved_user) {
		orgs_repo.save_user_organizations(user_id, org_names)!
	}
	return saved_user
}

fn (app &App) oauth_cb(mut ctx Context) veb.Result {
	code := extract_github_oauth_code(ctx.req.url) or {
		println('failed to get GitHub OAuth code: ${err}')
		return ctx.redirect('/')
	}

	resp := http.post_form(github_oauth_token_url, {
		'client_id':     app.config.gh.client_id
		'client_secret': app.config.gh.secret
		'code':          code
	}) or { return ctx.redirect('/') }
	result := parse_github_token_response(resp.body) or {
		println('failed to get GitHub access token: ${err}')
		return ctx.redirect('/')
	}
	user := app.upsert_github_oauth_user(result.access_token, result.refresh_token,
		result.expires_in) or {
		println('failed to complete GitHub login: ${err}')
		return ctx.redirect('/')
	}

	ctx.set_cookie(
		name:  'id'
		value: user.id.str()
	)
	ctx.set_cookie(
		name:  'q'
		value: user.random_id
	)
	// Continue the terminal device authorization after the user logs in.
	pending_code := device_user_code_from_callback(ctx)
	if pending_code != '' {
		ctx.set_cookie(
			name:    'device_user_code'
			value:   ''
			max_age: -1
		)
		return ctx.redirect('/device?user_code=${urllib.query_escape(pending_code)}')
	}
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
		ctx.cur_user = cur_user
	}
}

pub fn (app &App) auth_middleware(mut ctx Context) bool {
	return app.auth_api_token_middleware(mut ctx)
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
	return 'https://github.com/login/oauth/authorize?response_type=code&client_id=${urllib.query_escape(app.config.gh.client_id)}&scope=${github_oauth_scope}'
}

// login_link_for_device carries the typed device user code through GitHub OAuth
// so the approval page can be shown again after login.
fn (app &App) login_link_for_device(user_code string) string {
	if user_code == '' {
		return app.login_link()
	}
	return '${app.login_link()}&state=${urllib.query_escape(user_code)}'
}

// device_user_code_from_callback reads the user code carried through the GitHub
// OAuth state parameter or the cookie set on GET /device.
fn device_user_code_from_callback(ctx &Context) string {
	if question_mark_idx := ctx.req.url.index('?') {
		if values := urllib.parse_query(ctx.req.url[question_mark_idx + 1..]) {
			if state := values.get('state') {
				code := normalize_user_code(state)
				if code.len == 9 {
					return code
				}
			}
		}
	}
	if cookie := ctx.get_cookie('device_user_code') {
		code := normalize_user_code(cookie)
		if code.len == 9 {
			return code
		}
	}
	return ''
}

fn github_oauth_app_access_link(client_id string) string {
	return 'https://github.com/settings/connections/applications/${client_id}'
}

fn (app &App) github_oauth_app_access_link() string {
	return github_oauth_app_access_link(app.config.gh.client_id)
}
