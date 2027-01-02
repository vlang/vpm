module main

import veb
import config
import entity { Category, Package, User }
import db.pg
import net.http
import usecase.package
import lib.storage
import usecase.user
import time
import repo

pub struct Context {
	veb.Context
pub mut:
	// Request-specific data moved here
	cur_user User
	title    string
	// SHA-256 hash of the bearer token that authenticated this API request.
	api_token_hash string
	// Set when this request approved a device code.
	device_approved bool
}

@[heap]
pub struct App {
	veb.StaticHandler
	veb.Middleware[Context]
	config config.Config
	// veb reads this field to find the client address behind a reverse proxy.
	trusted_proxies []string
	// Sends GitHub requests; tests replace it.
	fetch fn (config http.FetchConfig) !http.Response = http.fetch

	device_code_limiter    &RateLimiter = new_rate_limiter(10, 10 * 60)
	device_poll_limiter    &RateLimiter = new_rate_limiter(device_max_polls, device_code_ttl_secs)
	device_approve_limiter &RateLimiter = new_rate_limiter(10, 10 * 60)
pub mut:
	// Global/Shared data stays here
	db      pg.DB
	storage storage.Provider

	// Shared cache data (Requires synchronization if updated concurrently,
	// but assuming single-threaded worker or simple reads for now)
	nr_packages               string
	categories                []Category
	new_packages              []Package
	recently_updated_packages []Package
	most_downloaded_packages  []Package
	last_update               time.Time
}

// Helper accessors now take the App (global)
fn (app &App) packages() package.UseCase {
	return package.UseCase{
		categories:    repo.categories(app.db)
		packages:      repo.packages(app.db)
		users:         repo.users(app.db, app.config.auth.token_key)
		organizations: repo.organizations(app.db)
		fetch:         app.fetch
	}
}

fn (app &App) users() user.UseCase {
	return user.UseCase{
		users: repo.users(app.db, app.config.auth.token_key)
	}
}

// Logic checks now operate on Context
fn (mut ctx Context) is_logged_in() bool {
	return ctx.cur_user.username != ''
}
