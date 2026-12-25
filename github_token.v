module main

import json2
import net.http
import net.urllib
import repo
import time
import entity { User }

const github_token_refresh_margin_secs = i64(5 * 60)
const github_oauth_scope = 'read:org+offline_access'
const github_oauth_token_url = 'https://github.com/login/oauth/access_token'
const github_api_base_url = 'https://api.github.com'

struct GitHubOAuthTokenResponse {
	access_token      string @[json: 'access_token']
	refresh_token     string @[json: 'refresh_token']
	expires_in        i64    @[json: 'expires_in']
	scope             string @[json: 'scope']
	token_type        string @[json: 'token_type']
	error             string @[json: 'error']
	error_description string @[json: 'error_description']
}

struct GitHubTokenResult {
	access_token  string @[json: '-']
	refresh_token string @[json: '-']
	expires_in    i64    @[json: 'expires_in']
}

// parse_github_token_response accepts both the JSON and form-encoded token
// responses GitHub returns from the OAuth access_token endpoint.
fn parse_github_token_response(body string) !GitHubTokenResult {
	trimmed := body.trim_space()
	if trimmed == '' {
		return error('GitHub OAuth response was empty')
	}
	mut access := ''
	mut refresh := ''
	mut expires_in := i64(0)
	mut err_name := ''
	mut err_description := ''
	if trimmed.starts_with('{') {
		resp := json_decode_github_token_response(trimmed)!
		access = resp.access_token
		refresh = resp.refresh_token
		expires_in = resp.expires_in
		err_name = resp.error
		err_description = resp.error_description
	} else {
		values := urllib.parse_query(trimmed)!
		access = values.get('access_token') or { '' }
		refresh = values.get('refresh_token') or { '' }
		expires_in = (values.get('expires_in') or { '' }).i64()
		err_name = values.get('error') or { '' }
		err_description = values.get('error_description') or { '' }
	}
	if err_description != '' {
		return error(err_description)
	}
	if err_name != '' {
		return error(err_name)
	}
	if access == '' {
		return error('GitHub OAuth response did not include access_token')
	}
	// GHES may ignore offline_access and omit refresh_token: keep no refresh
	// token and no expiry so the account continues to work with PAT semantics.
	if refresh == '' || expires_in <= 0 {
		refresh = ''
		expires_in = 0
	}
	return GitHubTokenResult{
		access_token:  access
		refresh_token: refresh
		expires_in:    expires_in
	}
}

fn json_decode_github_token_response(body string) !GitHubOAuthTokenResponse {
	return json2.decode[GitHubOAuthTokenResponse](body)!
}

fn github_token_expiry_from(expires_in i64, now i64) i64 {
	if expires_in <= 0 {
		return 0
	}
	return now + expires_in
}

// github_token_needs_refresh reports whether an OAuth access token is within
// `margin_secs` of its recorded expiry. Non-expiring tokens (expires_at == 0)
// are refreshed only reactively on a GitHub 401.
fn github_token_needs_refresh(expires_at i64, now i64, margin_secs i64) bool {
	return expires_at > 0 && expires_at - now <= margin_secs
}

// refresh_github_oauth_token exchanges a refresh token for a rotated access and
// refresh token pair at GitHub's OAuth token endpoint.
fn refresh_github_oauth_token(refresh_token string, client_id string, client_secret string) !GitHubTokenResult {
	if refresh_token == '' {
		return error('missing GitHub refresh token')
	}
	mut header := http.new_header(key: .content_type, value: 'application/x-www-form-urlencoded')
	header.set(.accept, 'application/json')
	resp := http.fetch(
		method: .post
		url:    github_oauth_token_url
		header: header
		data:   http.url_encode_form_data({
			'grant_type':    'refresh_token'
			'client_id':     client_id
			'client_secret': client_secret
			'refresh_token': refresh_token
		})
	)!
	if resp.status_code != 200 {
		return error('GitHub token refresh failed with status ${resp.status_code}')
	}
	return parse_github_token_response(resp.body)!
}

fn (app &App) users_repo() repo.UsersRepo {
	return repo.users(app.db, app.token_key)
}

// store_github_oauth_tokens persists rotated access/refresh tokens encrypted at
// rest. An empty refresh_token (GHES) or expires_in <= 0 leaves no expiry.
fn (app &App) store_github_oauth_tokens(user_id int, result GitHubTokenResult) ! {
	expires_at := github_token_expiry_from(if result.refresh_token == '' {
		0
	} else {
		result.expires_in
	}, time.now().unix())
	app.users_repo().update_github_tokens(user_id, result.access_token, result.refresh_token,
		expires_at)!
}

// valid_access_token implements package.GitHubTokenProvider: it decrypts the
// stored token and proactively refreshes it when close to expiry.
fn (app &App) valid_access_token(user User) !string {
	return app.valid_github_access_token(user, false)
}

// refresh_access_token implements package.GitHubTokenProvider: it forces a
// refresh-token exchange and persists the rotated tokens.
fn (app &App) refresh_access_token(user User) !string {
	if user.id == 0 {
		return error('unknown user')
	}
	stored := app.users_repo().github_tokens_for_user(user.id)!
	rotated := refresh_github_oauth_token(stored.refresh_token, app.config.gh.client_id,
		app.config.gh.secret)!
	new_refresh := if rotated.refresh_token != '' {
		rotated.refresh_token
	} else {
		stored.refresh_token
	}
	app.store_github_oauth_tokens(user.id, GitHubTokenResult{
		access_token:  rotated.access_token
		refresh_token: new_refresh
		expires_in:    rotated.expires_in
	})!
	return rotated.access_token
}

fn (app &App) valid_github_access_token(user User, force_refresh bool) !string {
	values := if user.id > 0 {
		app.users_repo().github_tokens_for_user(user.id) or { return error('GitHub token unavailable') }
	} else {
		repo.GitHubTokenValues{
			access_token:  repo.decrypt_token_value(app.token_key, user.github_token) or { '' }
			refresh_token: repo.decrypt_token_value(app.token_key, user.github_refresh_token) or { '' }
			expires_at:    user.github_token_expires_at
		}
	}
	now := time.now().unix()
	needs_refresh := force_refresh || github_token_needs_refresh(values.expires_at, now,
		github_token_refresh_margin_secs)
	if needs_refresh && values.refresh_token != '' {
		rotated := refresh_github_oauth_token(values.refresh_token, app.config.gh.client_id,
			app.config.gh.secret)!
		new_refresh := if rotated.refresh_token != '' {
			rotated.refresh_token
		} else {
			values.refresh_token
		}
		if user.id > 0 {
			app.store_github_oauth_tokens(user.id, GitHubTokenResult{
				access_token:  rotated.access_token
				refresh_token: new_refresh
				expires_in:    rotated.expires_in
			})!
		}
		return rotated.access_token
	}
	if force_refresh {
		return error('no GitHub refresh token available')
	}
	if values.access_token == '' {
		return error('no GitHub token available')
	}
	return values.access_token
}

// github_api_get_with_refresh performs a GitHub GET using the user's stored
// token, refreshing once and retrying if GitHub answers 401.
fn (app &App) github_api_get_with_refresh(url string, user User) (int, string) {
	token := app.valid_access_token(user) or { return 401, '' }
	resp := http.fetch(
		url:    url
		method: .get
		header: http.new_header(key: .authorization, value: 'token ${token}')
	) or { return 0, '' }
	if resp.status_code == 401 {
		if rotated := app.refresh_access_token(user) {
			retry := http.fetch(
				url:    url
				method: .get
				header: http.new_header(key: .authorization, value: 'token ${rotated}')
			) or { return 0, '' }
			return retry.status_code, retry.body
		}
	}
	return resp.status_code, resp.body
}
