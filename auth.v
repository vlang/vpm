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

struct GitHubAccessTokenResponse {
	access_token      string
	error             string
	error_description string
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

fn fetch_all_user_org_names(token string) ![]string {
	mut names := []string{}
	mut page := 1
	for {
		resp := http.fetch(
			url:    'https://api.github.com/user/orgs?per_page=${orgs_per_page}&page=${page}'
			method: .get
			header: http.new_header(key: .authorization, value: 'token ${token}')
		)!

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

// upsert_github_user verifies a GitHub token, creates or loads the matching VPM
// user, stores the GitHub token for live repository permission checks, and
// refreshes cached organization memberships.
fn (app &App) upsert_github_user(token string) !User {
	if token == '' {
		return error('empty GitHub token')
	}
	user_js := http.fetch(
		url:    'https://api.github.com/user'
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
	repo.users(app.db).update_github_token(user_id, token)!
	// Refresh cached organization memberships without clearing them on a transient GitHub failure.
	// Package operations still require a live repository permission check.
	mut orgs_repo := repo.organizations(app.db)
	if org_names := fetch_all_user_org_names(token) {
		orgs_repo.save_user_organizations(user_id, org_names)!
	}
	return app.users().get_by_id(user_id) or { existing_user }
}

fn (app &App) oauth_cb(mut ctx Context) veb.Result {
	code := extract_github_oauth_code(ctx.req.url) or {
		println('failed to get GitHub OAuth code: ${err}')
		return ctx.redirect('/')
	}

	resp := http.post_form('https://github.com/login/oauth/access_token', {
		'client_id':     app.config.gh.client_id
		'client_secret': app.config.gh.secret
		'code':          code
	}) or { return ctx.redirect('/') }
	token := extract_github_access_token(resp.body) or {
		println('failed to get GitHub access token: ${err}')
		return ctx.redirect('/')
	}
	user := app.upsert_github_user(token) or {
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
	return 'https://github.com/login/oauth/authorize?response_type=code&client_id=${app.config.gh.client_id}&scope=read:org'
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
