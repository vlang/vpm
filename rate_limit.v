module main

import sync

const device_code_rate_limit = 10
const device_code_rate_window_secs = 10 * 60
const device_token_rate_limit = 120
const device_token_rate_window_secs = 15 * 60
const device_code_max_polls = 120
const rate_limiter_max_keys = 4096
const rate_limiter_prune_interval = 60

// RateLimiter is a bounded, mutex-protected sliding-window counter map.
// Each bucket holds at most `limit` timestamps; the map holds at most
// rate_limiter_max_keys keys, evicting expired buckets and then the oldest key.
struct RateLimiter {
	mu &sync.Mutex
mut:
	buckets    map[string][]i64
	last_prune i64
}

fn new_rate_limiter() &RateLimiter {
	mut m := sync.Mutex{}
	return &RateLimiter{
		mu:      &m
		buckets: map[string][]i64{}
	}
}

fn (mut r RateLimiter) prune_expired(now i64, window_secs i64) {
	cutoff := now - window_secs
	for key, hits in r.buckets {
		if hits.len == 0 || hits[hits.len - 1] <= cutoff {
			r.buckets.delete(key)
		}
	}
	r.last_prune = now
}

fn (mut r RateLimiter) evict_one() {
	for key in r.buckets.keys() {
		r.buckets.delete(key)
		return
	}
}

// allow records one request for `key` when under `limit` in `window_secs`.
// It returns (allowed, retry_after_secs) with retry_after > 0 when denied.
fn (mut r RateLimiter) allow(key string, now i64, limit int, window_secs i64) (bool, i64) {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	if now >= r.last_prune + rate_limiter_prune_interval {
		r.prune_expired(now, window_secs)
	}
	cutoff := now - window_secs
	mut hits := r.buckets[key].clone()
	mut first_live := 0
	for first_live < hits.len && hits[first_live] <= cutoff {
		first_live++
	}
	if first_live > 0 {
		hits = hits[first_live..]
	}
	if hits.len >= limit {
		mut retry_after := hits[0] + window_secs - now
		if retry_after < 1 {
			retry_after = 1
		}
		r.buckets[key] = hits
		return false, retry_after
	}
	if key !in r.buckets && r.buckets.len >= rate_limiter_max_keys {
		r.prune_expired(now, window_secs)
		if r.buckets.len >= rate_limiter_max_keys {
			r.evict_one()
		}
	}
	hits << now
	r.buckets[key] = hits
	return true, 0
}

fn (mut r RateLimiter) len() int {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.buckets.len
}

// client_rate_limit_key uses veb's proxy-aware client IP resolution so
// spoofed X-Forwarded-For headers cannot bypass per-IP limits.
fn client_rate_limit_key(ctx &Context) string {
	ip := ctx.ip().trim_space()
	if ip == '' {
		return 'unknown'
	}
	return ip
}
