module main

import sync

const rate_limiter_max_keys = 4096

struct RateWindow {
mut:
	start i64
	count int
}

// RateLimiter allows `limit` requests per key in each period of `window_secs`.
struct RateLimiter {
	limit       int
	window_secs i64
mut:
	mu      sync.Mutex
	windows map[string]RateWindow
}

fn new_rate_limiter(limit int, window_secs i64) &RateLimiter {
	mut limiter := &RateLimiter{
		limit:       limit
		window_secs: window_secs
	}
	limiter.mu.init()
	return limiter
}

// allow counts one request for `key`. It returns 0 if the request is allowed, or the number of
// seconds after which the client can retry.
fn (mut r RateLimiter) allow(key string, now i64) i64 {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	mut window := r.windows[key]
	if now >= window.start + r.window_secs {
		window = RateWindow{
			start: now
		}
	}
	if window.count >= r.limit {
		return window.start + r.window_secs - now
	}
	window.count++
	if key !in r.windows && r.windows.len >= rate_limiter_max_keys {
		r.make_room(now)
	}
	r.windows[key] = window
	return 0
}

// make_room deletes the expired windows, or the oldest one if none has expired.
fn (mut r RateLimiter) make_room(now i64) {
	mut oldest := ''
	mut oldest_start := now + 1
	for key, window in r.windows.clone() {
		if now >= window.start + r.window_secs {
			r.windows.delete(key)
		} else if window.start < oldest_start {
			oldest = key
			oldest_start = window.start
		}
	}
	if r.windows.len >= rate_limiter_max_keys {
		r.windows.delete(oldest)
	}
}
