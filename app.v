module main

import veb
import config
import entity { Category, Package, User }
import db.pg
import usecase.package
import lib.storage
import usecase.user
import time
import repo

pub struct Context {
	veb.Context
pub mut:
	// Request-specific data moved here
	cur_user           User
	title              string
	api_token_hash     string
	api_token_scopes   string
	bearer_auth_failed bool
}

@[heap]
pub struct App {
	veb.StaticHandler
	veb.Middleware[Context]
	config config.Config
pub mut:
	// Global/Shared data stays here
	db      pg.DB
	storage storage.Provider

	// AES-256 key for stored GitHub tokens and bounded in-memory rate limiters.
	token_key            []u8
	device_code_limiter  &RateLimiter
	device_token_limiter &RateLimiter
	device_poll_limiter  &RateLimiter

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
		categories:     repo.categories(app.db)
		packages:       repo.packages(app.db)
		users:          app.users_repo()
		organizations:  repo.organizations(app.db)
		token_provider: app
	}
}

fn (app &App) users() user.UseCase {
	return user.UseCase{
		users: app.users_repo()
	}
}

// Logic checks now operate on Context
fn (mut ctx Context) is_logged_in() bool {
	return ctx.cur_user.username != ''
}
