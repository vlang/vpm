module main

import config
import db.pg
import entity { ApiToken, User }
import json2
import net
import net.http
import rand
import repo
import time
import veb

// Site is a running VPM with its own database and a fake GitHub.
struct Site {
	url     string
	db_name string
mut:
	db pg.DB
}

// Reply holds the fields of all JSON answers that the tests check.
struct Reply {
	error            string
	device_code      string
	user_code        string
	verification_uri string
	interval         int
	access_token     string
	token_type       string
	username         string
	push             bool
	ok               bool
	package          ReplyPackage
}

struct ReplyPackage {
	name        string
	url         string
	description string
}

fn connect_test_db(name string) !pg.DB {
	return *pg.connect(pg.Config{
		host:   'localhost'
		dbname: name
		user:   'postgres'
	})!
}

// fake_github knows the tokens `tok_<login>`. All users are members of `acme`, but only alice can
// push to its repositories.
fn fake_github(req http.FetchConfig) !http.Response {
	login := (req.header.get(.authorization) or { '' }).all_after('token tok_')
	known := login in ['alice', 'bob', 'carol', 'mallory']
	status, body := match true {
		req.url == 'https://github.com/login/oauth/access_token' {
			200, 'access_token=tok_' + req.data.all_after('code=').all_before('&')
		}
		req.url.starts_with('https://github.com/') {
			200, ''
		}
		!known {
			401, '{}'
		}
		req.url == 'https://api.github.com/user' {
			200, '{"login":"${login}"}'
		}
		req.url.starts_with('https://api.github.com/user/orgs') {
			200, '[{"login":"acme"}]'
		}
		req.url.starts_with('https://api.github.com/repos/acme/') {
			200, '{"permissions":{"push":${login == 'alice'}}}'
		}
		else {
			404, '{}'
		}
	}
	return http.Response{
		status_code: status
		body:        body
	}
}

fn start_site(root_url string) ?&Site {
	db_name := 'vpm_test_${rand.u32()}'
	mut bootstrap := connect_test_db('postgres') or {
		eprintln('skipping: no local postgres reachable: ${err}')
		return none
	}
	bootstrap.exec('CREATE DATABASE ${db_name}') or { panic(err) }
	bootstrap.close() or {}
	db := connect_test_db(db_name) or { panic(err) }
	repo.migrate(db) or { panic(err) }

	mut listener := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	port := int(listener.addr() or { panic(err) }.port() or { panic(err) })
	listener.close() or {}
	mut app := &App{
		config:          config.Config{
			root_url: root_url
			gh:       config.Github{
				client_id: 'client'
			}
		}
		db:              db
		fetch:           fake_github
		trusted_proxies: ['127.0.0.1']
	}
	app.use(handler: app.auth_middleware)
	spawn veb.run_at[App, Context](mut app,
		host:                 '127.0.0.1'
		port:                 port
		family:               .ip
		show_startup_message: false
	)
	mut site := &Site{
		url:     'http://127.0.0.1:${port}'
		db_name: db_name
		db:      db
	}
	for _ in 0 .. 100 {
		if _ := http.get('${site.url}/api/me') {
			break
		}
		time.sleep(50 * time.millisecond)
	}
	for name in ['alice', 'bob', 'mallory'] {
		user := User{
			username:     name
			random_id:    'session_${name}'
			github_token: 'tok_${name}'
		}
		sql db {
			insert user into User
		} or { panic(err) }
	}
	return site
}

fn (mut s Site) stop() {
	s.db.close() or {}
	mut bootstrap := connect_test_db('postgres') or { return }
	bootstrap.exec('DROP DATABASE IF EXISTS ${s.db_name} WITH (FORCE)') or { eprintln(err) }
	bootstrap.close() or {}
}

fn (mut s Site) exec(query string) string {
	rows := s.db.exec(query) or { panic(err) }
	return if rows.len > 0 && rows[0].vals.len > 0 { rows[0].val(0) } else { '' }
}

fn (mut s Site) session(name string) map[string]string {
	return {
		'id': s.exec('SELECT id FROM "user" WHERE username = \'${name}\'')
		'q':  s.exec('SELECT random_id FROM "user" WHERE username = \'${name}\'')
	}
}

@[params]
struct Req {
	method  http.Method = .get
	cookies map[string]string
	bearer  string
	form    map[string]string
	// Address of the client behind the proxy.
	client string
}

fn (s &Site) send(path string, req Req) http.Response {
	mut header := http.Header{}
	if req.bearer != '' {
		header.add(.authorization, 'Bearer ${req.bearer}')
	}
	if req.client != '' {
		header.add(.x_forwarded_for, req.client)
	}
	if req.form.len > 0 {
		header.add(.content_type, 'application/x-www-form-urlencoded')
	}
	return http.fetch(
		url:            s.url + path
		method:         req.method
		header:         header
		cookies:        req.cookies
		data:           http.url_encode_form_data(req.form)
		allow_redirect: false
	) or { panic('${req.method} ${path}: ${err}') }
}

fn reply(resp http.Response) Reply {
	return json2.decode[Reply](resp.body) or { panic('${err}: ${resp.body}') }
}

fn cookie_of(resp http.Response, name string) ?http.Cookie {
	for cookie in resp.cookies() {
		if cookie.name == name {
			return cookie
		}
	}
	return none
}

fn (s &Site) poll(device_code string) http.Response {
	return s.send('/api/auth/device/token?device_code=${device_code}')
}

fn (s &Site) start_login() Reply {
	resp := s.send('/api/auth/device/code', method: .post)
	assert resp.status_code == 200, resp.body
	return reply(resp)
}

fn (mut s Site) approve(name string, user_code string) http.Response {
	page := s.send('/device', cookies: s.session(name))
	return s.send('/device/authorize',
		method:  .post
		cookies: s.session(name)
		form:    {
			'csrf_token': page.body.all_after("name='csrf_token' value='").all_before("'")
			'user_code':  user_code
		}
	)
}

fn (mut s Site) site_token(name string) string {
	code := s.start_login()
	assert s.approve(name, code.user_code).status_code == 200
	token := reply(s.poll(code.device_code)).access_token
	assert token.len == 64
	return token
}

fn test_device_login() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	code := s.start_login()
	assert code.device_code.len == 64
	assert code.verification_uri == 'http://localhost/device'
	assert code.interval == device_poll_interval
	assert s.exec("SELECT count(*) FROM deviceauth WHERE device_code_hash = '${code.device_code}'") == '0'

	first := s.poll(code.device_code)
	assert first.status_code == 400
	assert reply(first).error == 'authorization_pending'
	assert reply(s.poll(code.device_code)).error == 'slow_down'
	s.exec('UPDATE deviceauth SET last_polled_at = last_polled_at - ${device_poll_interval}')
	assert reply(s.poll(code.device_code)).error == 'authorization_pending'
	assert reply(s.poll('unknown')).error == 'expired_token'
	assert reply(s.send('/api/auth/device/token')).error == 'expired_token'

	approved := s.approve('alice', code.user_code.to_lower())
	assert approved.status_code == 200, approved.body
	assert approved.body.contains('return to your terminal')
	deleted := cookie_of(approved, device_user_code_cookie)?
	assert deleted.max_age == -1 && deleted.path == '/'

	// An approved code can be neither approved again nor taken over.
	assert s.approve('bob', code.user_code).status_code == 400

	issued := s.poll(code.device_code)
	assert issued.status_code == 200, issued.body
	assert issued.header.get(.cache_control)? == 'no-store'
	token := reply(issued)
	assert token.access_token.len == 64
	assert token.token_type == 'bearer'
	assert token.username == 'alice'
	assert s.exec('SELECT token_hash FROM apitoken') == hash_token(token.access_token)
	assert reply(s.poll(code.device_code)).error == 'expired_token', 'a code yields one token'
	assert s.exec('SELECT count(*) FROM apitoken') == '1'

	me := s.send('/api/me', bearer: token.access_token)
	assert me.status_code == 200
	assert reply(me).username == 'alice'

	// Device logins only change state with POST.
	assert s.send('/api/auth/device/code').status_code == 405
	assert s.send('/device/authorize', cookies: s.session('alice')).status_code == 405
}

fn test_device_code_expiry_and_cleanup() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	pending := s.start_login()
	approved := s.start_login()
	assert s.approve('alice', approved.user_code).status_code == 200
	s.exec('UPDATE deviceauth SET expires_at = 1')
	assert reply(s.poll(pending.device_code)).error == 'expired_token'
	assert reply(s.poll(approved.device_code)).error == 'expired_token'
	assert s.approve('alice', pending.user_code).status_code == 400
	s.start_login()
	assert s.exec('SELECT count(*) FROM deviceauth') == '1'

	old := s.site_token('alice')
	s.exec('UPDATE apitoken SET expires_at = 1')
	assert s.send('/api/me', bearer: old).status_code == 401
	s.site_token('alice')
	assert s.exec('SELECT count(*) FROM apitoken') == '1'
}

fn test_blocked_users_are_refused() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	token := s.site_token('mallory')
	waiting := s.start_login()
	assert s.approve('mallory', waiting.user_code).status_code == 200
	cookies := s.session('mallory')
	assert s.send('/api/me', cookies: cookies).status_code == 200
	s.exec('UPDATE "user" SET is_blocked = true WHERE username = \'mallory\'')

	assert s.send('/api/me', cookies: cookies).status_code == 401
	by_bearer := s.send('/api/me', bearer: token)
	assert by_bearer.status_code == 403
	assert reply(by_bearer).error == 'this account is blocked'
	denied := s.poll(waiting.device_code)
	assert denied.status_code == 400
	assert reply(denied).error == 'access_denied'
	assert s.exec('SELECT count(*) FROM apitoken') == '1'
	other := s.start_login()
	assert s.approve('mallory', other.user_code).status_code == 401
}

fn test_bearer_tokens_work_only_on_the_api() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	token := s.site_token('alice')
	alice := s.session('alice')
	created := s.send('/api/packages',
		method: .post
		bearer: token
		form:   {
			'name': 'tool'
			'url':  'https://github.com/alice/tool'
		}
	)
	assert created.status_code == 201, created.body

	// A bearer token does not replace the cookie session of the pages.
	s.send('/packages/alice.tool/delete', method: .post, bearer: token, form: {
		'name': 'alice.tool'
	})
	s.send('/packages/alice.tool/edit', method: .post, bearer: token, form: {
		'name': 'renamed'
	})
	s.send('/create_package', method: .post, bearer: token, form: {
		'name': 'other'
		'url':  'https://github.com/alice/other'
	})
	id := s.exec('SELECT id FROM package')
	assert s.send('/api/packages/id/${id}', method: .delete, bearer: token).status_code == 401
	s.send('/delete_package/${id}', method: .post, bearer: token)
	assert s.exec("SELECT string_agg(name, ',') FROM package") == 'alice.tool'
	code := s.start_login()
	assert s.send('/device/authorize', method: .post, bearer: token, form: {
		'user_code':  code.user_code
		'csrf_token': s.send('/device', cookies: alice).body.all_after("name='csrf_token' value='").all_before("'")
	}).status_code == 401
	assert reply(s.poll(code.device_code)).error == 'authorization_pending'

	// An invalid token is not replaced by the cookie session.
	for path in ['/api/me', '/api/repos/acme/lib/access'] {
		resp := s.send(path, bearer: 'wrong', cookies: alice)
		assert resp.status_code == 401
		assert reply(resp).error == 'invalid or expired bearer token'
		assert s.send(path).status_code == 401
		assert s.send(path, cookies: alice).status_code == 200
	}
	assert s.send('/api/packages/alice.tool',
		method:  .put
		bearer:  'wrong'
		cookies: alice
		form:    {
			'description': 'x'
		}
	).status_code == 401

	// A token without the publish scope can only read its owner.
	now := time.now().unix()
	repo.api_tokens(s.db).create(ApiToken{
		user_id:    alice['id'].int()
		token_hash: hash_token('read-only')
		created_at: now
		expires_at: now + 60
		scopes:     'read'
	})!
	assert s.send('/api/me', bearer: 'read-only').status_code == 200
	for resp in [
		s.send('/api/repos/acme/lib/access', bearer: 'read-only'),
		s.send('/api/packages', method: .post, bearer: 'read-only', form: {
			'name': 'other'
			'url':  'https://github.com/alice/other'
		}),
		s.send('/api/packages/alice.tool', method: .put, bearer: 'read-only', form: {
			'description': 'x'
		}),
	] {
		assert resp.status_code == 403
		assert reply(resp).error == 'token lacks publish scope'
	}

	// Revocation needs the token itself, and is final.
	assert s.send('/api/tokens/current', method: .delete, cookies: alice).status_code == 401
	assert s.send('/api/tokens/current', bearer: token).status_code == 405
	assert s.send('/api/me', bearer: token).status_code == 200
	revoked := s.send('/api/tokens/current', method: .delete, bearer: token)
	assert revoked.status_code == 200
	assert reply(revoked).ok
	assert s.send('/api/me', bearer: token).status_code == 401
}

fn test_repo_access() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	alice := s.site_token('alice')
	allowed := s.send('/api/repos/acme/lib/access', bearer: alice)
	assert allowed.status_code == 200
	assert reply(allowed).push
	denied := s.send('/api/repos/acme/lib/access', bearer: s.site_token('bob'))
	assert denied.status_code == 200
	assert !reply(denied).push
	assert s.send('/api/repos/nobody/lib/access', bearer: alice).status_code == 404

	// GitHub answers 401 for this token.
	s.exec('UPDATE "user" SET github_token = \'tok_expired\'')
	expired := s.send('/api/repos/acme/lib/access', bearer: alice)
	assert expired.status_code == 403
	assert reply(expired).error.contains('log in to VPM again')
}

fn test_publish_packages() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	alice := s.site_token('alice')
	bob := s.site_token('bob')
	create := fn [s] (token string, name string, url string) http.Response {
		return s.send('/api/packages',
			method: .post
			bearer: token
			form:   {
				'name':        name
				'url':         url
				'description': 'about ${name}'
			}
		)
	}
	first := create(alice, 'one', 'https://github.com/alice/one')
	assert first.status_code == 201, first.body
	assert reply(first).package.name == 'alice.one'
	assert create(alice, 'two', 'https://github.com/alice/two').status_code == 201
	assert create('', 'six', 'https://github.com/alice/six').status_code == 401

	taken := 'A package with this name already exists'
	duplicate := create(alice, 'one', 'https://github.com/alice/three')
	assert duplicate.status_code == 409
	assert reply(duplicate).error == taken
	assert create(alice, 'three', 'https://github.com/alice/one').status_code == 409

	update := fn [s] (token string, name string, form map[string]string) http.Response {
		return s.send('/api/packages/${name}', method: .put, bearer: token, form: form)
	}
	renamed := update(alice, 'alice.two', {
		'name': 'one'
	})
	assert renamed.status_code == 409
	assert reply(renamed).error == taken
	updated := update(alice, 'alice.two', {
		'name': 'four'
	})
	assert updated.status_code == 200, updated.body
	assert reply(updated).package == ReplyPackage{
		name:        'alice.four'
		url:         'https://github.com/alice/two'
		description: 'about two'
	}
	assert update(alice, 'alice.none', {
		'name': 'x'
	}).status_code == 404

	// Only the owner can change or delete a package.
	assert update(bob, 'alice.one', {
		'description': 'stolen'
	}).status_code == 403
	id := s.exec("SELECT id FROM package WHERE name = 'alice.one'")
	s.send('/api/packages/id/${id}', method: .delete, cookies: s.session('bob'))
	assert s.exec('SELECT description FROM package WHERE id = ${id}') == 'about one'
	assert s.send('/api/packages/id/${id}', method: .delete, cookies: s.session('alice')).status_code == 200
	assert s.exec('SELECT count(*) FROM package WHERE id = ${id}') == '0'

	// Organization packages need push access to the repository.
	mut organizations := repo.organizations(s.db)
	for name in ['alice', 'bob'] {
		organizations.save_user_organizations(s.session(name)['id'].int(), ['acme'])!
	}
	refused := create(bob, 'lib', 'https://github.com/acme/lib')
	assert refused.status_code == 403
	assert reply(refused).error.contains('push access')
	assert create(alice, 'lib', 'https://github.com/acme/lib').status_code == 201
	s.exec('UPDATE "user" SET github_token = \'tok_expired\'')
	expired := update(alice, 'acme.lib', {
		'description': 'new'
	})
	assert expired.status_code == 403
	assert reply(expired).error.contains('log in to VPM again')
}

fn test_device_page_escapes_input_and_checks_csrf() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	alice := s.session('alice')
	attack := '%3Cscript%3Ealert(1)%3C/script%3E'
	for cookies in [alice, map[string]string{}] {
		page := s.send('/device?error=${attack}&user_code=${attack}&approved=1', cookies: cookies)
		assert page.status_code == 200
		assert !page.body.contains('alert(1)')
		assert !page.body.contains('return to your terminal')
	}
	s.exec('UPDATE "user" SET username = \'<b>bob\' WHERE username = \'bob\'')
	escaped := s.send('/device', cookies: {
		'id': s.exec('SELECT id FROM "user" WHERE random_id = \'session_bob\'')
		'q':  'session_bob'
	})
	assert escaped.body.contains('&lt;b&gt;bob')
	assert !escaped.body.contains('<b>bob')

	code := s.start_login()
	mallory := s.send('/device', cookies: s.session('mallory')).body
	for token in ['', 'wrong', mallory.all_after("name='csrf_token' value='").all_before("'")] {
		resp := s.send('/device/authorize', method: .post, cookies: alice, form: {
			'csrf_token': token
			'user_code':  code.user_code
		})
		assert resp.status_code == 403
	}
	assert reply(s.poll(code.device_code)).error == 'authorization_pending'
}

fn test_rate_limits() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	for _ in 0 .. 10 {
		assert s.approve('bob', 'AAAA-AAAA').status_code == 400
	}
	guess := s.approve('bob', 'AAAA-AAAA')
	assert guess.status_code == 429
	assert guess.header.get(.retry_after)?.int() > 0

	a := s.start_login()
	b := s.start_login()
	for _ in 0 .. device_max_polls {
		assert s.poll(a.device_code).status_code == 400
	}
	assert s.poll(a.device_code).status_code == 429
	assert reply(s.poll(b.device_code)).error == 'authorization_pending', 'other clients can still poll'

	for _ in 0 .. 8 {
		s.start_login()
	}
	refused := s.send('/api/auth/device/code', method: .post)
	assert refused.status_code == 429
	assert reply(refused).error == 'too_many_requests'
	assert refused.header.get(.retry_after)?.int() > 0
	// Clients behind a trusted proxy have separate limits.
	assert s.send('/api/auth/device/code', method: .post, client: '192.0.2.1').status_code == 200
}

fn test_github_login_checks_state() {
	mut s := start_site('https://vpm.example') or { return }
	defer { s.stop() }

	login := s.send('/login')
	assert login.status_code == 302
	state := cookie_of(login, oauth_state_cookie)?
	assert state.value.len == 64
	assert state.http_only && state.secure && state.same_site == .same_site_lax_mode
	location := login.header.get(.location)?
	assert location.starts_with('https://github.com/login/oauth/authorize?')
	assert location.contains('scope=read:org&state=${state.value}')
	assert s.send('/login').header.get(.location)? != location

	for callback, cookies in {
		'/oauth_cb?code=alice&state=wrong':          {
			oauth_state_cookie: state.value
		}
		'/oauth_cb?code=alice':                      {
			oauth_state_cookie: state.value
		}
		'/oauth_cb?code=alice&state=${state.value}': map[string]string{}
		'/oauth_cb?code=alice&state=':               {
			oauth_state_cookie: ''
		}
	} {
		resp := s.send(callback, cookies: cookies)
		assert resp.header.get(.location)? == '/'
		assert cookie_of(resp, 'id') == none
	}

	done := s.send('/oauth_cb?code=alice&state=${state.value}', cookies: {
		oauth_state_cookie: state.value
	})
	assert done.header.get(.location)? == '/new'
	for name, value in s.session('alice') {
		cookie := cookie_of(done, name)?
		assert cookie.value == value
		assert cookie.http_only && cookie.secure && cookie.same_site == .same_site_lax_mode
	}
	assert cookie_of(done, oauth_state_cookie)?.max_age == -1

	// A login that started on the device page returns to it, with or without a code.
	for query in ['', '?user_code=abcd-efgh'] {
		page := s.send('/device${query}')
		assert !page.body.contains('github.com/login')
		pending := cookie_of(page, device_user_code_cookie)?
		assert pending.path == '/' && pending.http_only
		back := s.send('/oauth_cb?code=alice&state=${state.value}', cookies: {
			oauth_state_cookie:      state.value
			device_user_code_cookie: pending.value
		})
		assert back.header.get(.location)? == '/device'
		mut cookies := s.session('alice')
		cookies[device_user_code_cookie] = pending.value
		form := s.send('/device', cookies: cookies).body
		assert form.contains("name='user_code'")
		assert form.contains("ABCD-EFGH'>") == (query != '')
	}
}

fn test_github_login_creates_strong_session_secrets() {
	mut s := start_site('http://localhost') or { return }
	defer { s.stop() }

	state := cookie_of(s.send('/login'), oauth_state_cookie)?.value
	login := fn [s, state] (name string) http.Response {
		return s.send('/oauth_cb?code=${name}&state=${state}', cookies: {
			oauth_state_cookie: state
		})
	}
	// A new user gets a secret that later logins reuse, so that other browsers stay logged in.
	carol := cookie_of(login('carol'), 'q')?.value
	assert carol.len == 64 && carol.contains_only('0123456789abcdef')
	assert s.session('carol')['q'] == carol
	assert cookie_of(login('carol'), 'q')?.value == carol

	// A session of an older version works until the user logs in again, which replaces its secret.
	old := s.session('alice')
	assert old['q'] == 'session_alice'
	assert s.send('/api/me', cookies: old).status_code == 200
	assert cookie_of(login('alice'), 'q')?.value == s.session('alice')['q']
	renewed := s.session('alice')
	assert renewed['q'].len == 64 && renewed['q'] != carol
	assert s.send('/api/me', cookies: renewed).status_code == 200
	assert s.send('/api/me', cookies: old).status_code == 401
}
