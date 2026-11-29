module entity

import time

@[json: 'package']
pub struct Package {
pub mut:
	id            int    @[primary; sql: serial]
	name          string @[unique]
	description   string
	documentation string
	url           string
	nr_downloads  int
	vcs           string = 'git'
	user_id       int
	author_id     int  @[json: '-']
	author        User @[sql: '-']
	stars         int
	is_flatten    bool // No need to mention author of package, example `ui`
	updated_at    time.Time = time.now()
	created_at    time.Time = time.now()
}

pub fn (p Package) format_name() string {
	return p.name
}

// is_top_level reports whether the package is installed by its bare name
// (`v install ui`) rather than with an owner prefix (`v install owner.ui`).
pub fn (p Package) is_top_level() bool {
	return !p.name.contains('.')
}

pub fn (p Package) belongs_to_user(user_id int) bool {
	return p.user_id == user_id
}
