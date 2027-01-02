module package

import entity { Category, Package, User }
import net.http

// Test helper function: extract_owner_from_url
fn test_extract_owner_from_url_https() {
	assert extract_owner_from_url('https://github.com/v-hono/v-hono-core') == 'v-hono'
	assert extract_owner_from_url('https://github.com/meiseayoung/my-package') == 'meiseayoung'
	assert extract_owner_from_url('https://github.com/vlang/vpm') == 'vlang'
}

fn test_extract_owner_from_url_http() {
	assert extract_owner_from_url('http://github.com/v-hono/v-hono-core') == 'v-hono'
	assert extract_owner_from_url('http://github.com/meiseayoung/my-package') == 'meiseayoung'
}

fn test_extract_owner_from_url_edge_cases() {
	// Empty URL
	assert extract_owner_from_url('') == ''
	// URL without path
	assert extract_owner_from_url('https://github.com/') == ''
	// URL with only owner
	assert extract_owner_from_url('https://github.com/owner') == 'owner'
}

// Test check_vcs function (backward compatibility)
fn test_check_vcs_own_account() {
	// User can publish from their own account
	result := check_vcs('https://github.com/meiseayoung/my-package', 'meiseayoung', false) or {
		assert false, 'should not fail for own account'
		return
	}
	assert result == 'github'
}

fn test_check_vcs_other_account_fails() {
	// User cannot publish from another user's account
	check_vcs('https://github.com/other-user/package', 'meiseayoung', false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'should fail for other account'
}

fn test_check_vcs_admin_bypass() {
	// Any admin (is_admin: true) can publish from any account.
	result := check_vcs('https://github.com/any-user/package', 'someone', true) or {
		assert false, 'admin should be able to publish from any account'
		return
	}
	assert result == 'github'
}

fn test_check_vcs_non_admin_still_restricted() {
	check_vcs('https://github.com/any-user/package', 'medvednikov', false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'non-admin must not bypass ownership checks'
}

fn test_check_vcs_unsupported_vcs() {
	// Unsupported VCS should fail
	check_vcs('https://gitlab.com/user/package', 'user', false) or {
		assert err.msg().contains('unsupported')
		return
	}
	assert false, 'should fail for unsupported vcs'
}

// Test check_vcs_with_orgs function (new functionality)
fn test_check_vcs_with_orgs_own_account() {
	// User can still publish from their own account
	result := check_vcs_with_orgs('https://github.com/meiseayoung/my-package', 'meiseayoung', [],
		false) or {
		assert false, 'should not fail for own account'
		return
	}
	assert result == 'github'
}

fn test_check_vcs_with_orgs_member_org() {
	// User can publish from organization they belong to
	user_orgs := ['v-hono', 'another-org']
	result := check_vcs_with_orgs('https://github.com/v-hono/v-hono-core', 'meiseayoung',
		user_orgs, false) or {
		assert false, 'should not fail for member organization: ${err}'
		return
	}
	assert result == 'github'
}

fn test_check_vcs_with_orgs_non_member_org_fails() {
	// User cannot publish from organization they don't belong to
	user_orgs := ['my-org']
	check_vcs_with_orgs('https://github.com/other-org/package', 'meiseayoung', user_orgs, false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'should fail for non-member organization'
}

fn test_check_vcs_with_orgs_empty_orgs() {
	// With empty orgs list, should behave like check_vcs
	check_vcs_with_orgs('https://github.com/some-org/package', 'meiseayoung', [], false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'should fail with empty orgs list'
}

fn test_check_vcs_with_orgs_multiple_orgs() {
	// User belongs to multiple organizations
	user_orgs := ['org1', 'org2', 'v-hono', 'org3']

	// Can publish from any of them
	result1 := check_vcs_with_orgs('https://github.com/org1/package', 'user', user_orgs, false) or {
		assert false, 'should work for org1'
		return
	}
	assert result1 == 'github'

	result2 := check_vcs_with_orgs('https://github.com/v-hono/package', 'user', user_orgs, false) or {
		assert false, 'should work for v-hono'
		return
	}
	assert result2 == 'github'
}

fn test_check_vcs_with_orgs_org_prefix_bypass() {
	user_orgs := ['acme']
	check_vcs_with_orgs('https://github.com/acme-inc/some-repository', 'someone', user_orgs, false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'membership in acme must not authorize acme-inc'
}

fn test_check_vcs_with_orgs_account_prefix_bypass() {
	check_vcs_with_orgs('https://github.com/meiseayoung-clone/repo', 'meiseayoung', [], false) or {
		assert err.msg().contains('own account') || err.msg().contains('organization')
		return
	}
	assert false, 'own-account prefix match must not authorize a different account'
}

fn test_check_vcs_with_orgs_case_insensitive() {
	result := check_vcs_with_orgs('https://github.com/Acme/repo', 'someone', ['acme'], false) or {
		assert false, 'organization match should be case-insensitive: ${err}'
		return
	}
	assert result == 'github'
}

fn test_check_vcs_with_orgs_http_protocol() {
	// Should work with http protocol too
	user_orgs := ['v-hono']
	result := check_vcs_with_orgs('http://github.com/v-hono/package', 'meiseayoung', user_orgs,
		false) or {
		assert false, 'should work with http protocol'
		return
	}
	assert result == 'github'
}

fn test_resolve_owner_prefix_own_account() {
	assert resolve_owner_prefix('https://github.com/meiseayoung/pkg', 'meiseayoung', []) == 'meiseayoung'
}

fn test_resolve_owner_prefix_member_org() {
	prefix := resolve_owner_prefix('https://github.com/v-hono/pkg', 'meiseayoung', [
		'v-hono',
		'other',
	])
	assert prefix == 'v-hono'
}

fn test_resolve_owner_prefix_falls_back_to_username() {
	// If the URL's owner isn't the user's own account or a known
	// organization, fall back to the user's own namespace rather than
	// letting an arbitrary owner segment become the package prefix.
	prefix := resolve_owner_prefix('https://github.com/some-other-org/pkg', 'meiseayoung', [
		'v-hono',
	])
	assert prefix == 'meiseayoung'
}

fn test_resolve_owner_prefix_bypass() {
	prefix := resolve_owner_prefix('https://github.com/acme-inc/pkg', 'someone', [
		'acme',
	])
	assert prefix == 'someone'
}

fn test_resolve_owner_prefix_case_insensitive() {
	prefix := resolve_owner_prefix('https://github.com/Acme/pkg', 'someone', ['acme'])
	assert prefix == 'acme'
}

fn test_resolve_package_prefix_admin_uses_url_owner() {
	prefix := resolve_package_prefix('https://github.com/acme/pkg', 'admin', []string{}, true)
	assert prefix == 'acme'
}

fn test_resolve_package_prefix_non_admin_unknown_owner_falls_back_to_username() {
	prefix := resolve_package_prefix('https://github.com/acme/pkg', 'someone', []string{}, false)
	assert prefix == 'someone'
}

// Test is_valid_mod_name function
fn test_is_valid_mod_name_valid() {
	assert is_valid_mod_name('hono') == true
	assert is_valid_mod_name('my.package') == true
	assert is_valid_mod_name('Package123') == true
	assert is_valid_mod_name('ab') == true // minimum length
}

fn test_is_valid_mod_name_invalid() {
	assert is_valid_mod_name('a') == false // too short
	assert is_valid_mod_name('') == false // empty
	assert is_valid_mod_name('my-package') == false // contains hyphen
	assert is_valid_mod_name('my_package') == false // contains underscore
	assert is_valid_mod_name('my package') == false // contains space
	assert is_valid_mod_name('@scope/package') == false // contains @ and /
}

fn test_is_valid_mod_name_max_length() {
	// max_name_len is 35
	valid_name := 'a'.repeat(35)
	assert is_valid_mod_name(valid_name) == true

	invalid_name := 'a'.repeat(36)
	assert is_valid_mod_name(invalid_name) == false
}

fn test_extract_repo_name_from_url() {
	assert extract_repo_name_from_url('https://github.com/v-hono/v-hono-core') == 'v-hono-core'
	assert extract_repo_name_from_url('https://github.com/vlang/vpm.git') == 'vpm'
	assert extract_repo_name_from_url('https://github.com/vlang/vpm/') == 'vpm'
	assert extract_repo_name_from_url('https://github.com/vlang/vpm/issues/1') == 'vpm'
	assert extract_repo_name_from_url('https://github.com/owner') == ''
	assert extract_repo_name_from_url('') == ''
}

fn test_parse_repo_url_accepts_known_host() {
	parsed := parse_repo_url('https://github.com/v-hono/v-hono-core') or {
		assert false, 'should accept a github.com URL: ${err}'
		return
	}
	assert parsed.vcs_name == 'github'
	assert parsed.owner == 'v-hono'
	assert parsed.repo_name == 'v-hono-core'
}

fn test_parse_repo_url_rejects_unknown_host() {
	parse_repo_url('https://gitlab.com/owner/repo') or {
		assert err.msg().contains('unsupported')
		return
	}
	assert false, 'should reject a host not in allowed_vcs'
}

// No test that uses this may send a request.
fn repo_access_use_case() UseCase {
	return UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{}
		users:         FakeUsersRepoForDelete{}
		organizations: FakeOrganizationsRepoForDelete{}
		fetch:         fn (config http.FetchConfig) !http.Response {
			assert false, 'unexpected request to ${config.url}'
			return error('unexpected request')
		}
	}
}

fn test_own_account_skips_repo_access_check() {
	repo_access_use_case().require_repo_write_access('https://github.com/meiseayoung/pkg', User{ username: 'meiseayoung' }, 'meiseayoung') or {
		assert false, 'should not check permissions for own-account submissions: ${err}'
		return
	}
}

fn test_repo_access_fails_without_token() {
	repo_access_use_case().require_repo_write_access('https://github.com/acme/pkg', User{ username: 'someone' }, 'acme') or {
		assert err.msg().contains('push access')
		return
	}
	assert false, 'org-prefixed submission with no token must not be authorized'
}

fn test_require_repo_write_access_skips_check_for_admin() {
	repo_access_use_case().require_repo_write_access('https://github.com/acme/pkg', User{ username: 'admin', is_admin: true }, 'acme') or {
		assert false, 'admin create should bypass the live GitHub repo-access check: ${err}'
		return
	}
}

fn test_flattened_personal_package_skips_access_check() {
	repo_access_use_case().require_repo_write_access('https://github.com/meiseayoung/ui', User{ username: 'meiseayoung' }, 'ui') or {
		assert false, 'a flattened personal package must not require a live GitHub check: ${err}'
		return
	}
}

fn test_package_prefix() {
	assert package_prefix('v-hono.hono') == 'v-hono'
	assert package_prefix('meiseayoung.mypkg') == 'meiseayoung'
	assert package_prefix('noprefix') == 'noprefix'
	assert package_prefix('') == ''
}

// Minimal fakes for UseCase.delete()'s dependencies. delete_calls/get_by_id_pkg
// are pointers so a value receiver method can still record what happened
// for the test to observe.
struct FakeCategoriesRepoForDelete {}

fn (r FakeCategoriesRepoForDelete) add_category_to_package(category_id int, package_id int) ! {}

fn (r FakeCategoriesRepoForDelete) get(slug string) !Category {
	return error('not found')
}

fn (r FakeCategoriesRepoForDelete) get_all() ![]Category {
	return []Category{}
}

fn (r FakeCategoriesRepoForDelete) get_category_packages(category_id int) ![]Package {
	return []Package{}
}

fn (r FakeCategoriesRepoForDelete) get_package_categories(package_id int) ![]Category {
	return []Category{}
}

fn (r FakeCategoriesRepoForDelete) set_package_categories(package_id int, category_ids []int) ! {}

fn (r FakeCategoriesRepoForDelete) update_category_stats(category_id int) ! {}

struct FakeOrganizationsRepoForDelete {}

fn (r FakeOrganizationsRepoForDelete) get_user_org_names(user_id int) []string {
	return []string{}
}

struct FakeUsersRepoForDelete {
	owner User
}

fn (r FakeUsersRepoForDelete) get_by_id(id int) ?User {
	return r.owner
}

struct FakePackagesRepoForDelete {
	pkg                 Package
	delete_calls        &int = unsafe { nil }
	last_delete_user_id &int = unsafe { nil }
	existing_names      []string
	renamed_to          &string = unsafe { nil }
}

fn (r FakePackagesRepoForDelete) all() []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) get(name string) !Package {
	if name in r.existing_names {
		return Package{
			name: name
		}
	}
	return error('not found')
}

fn (r FakePackagesRepoForDelete) get_by_id(id int) !Package {
	return r.pkg
}

fn (r FakePackagesRepoForDelete) find_by_query(query string) []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) find_by_url(url string) []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) find_by_user(user_id int) []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) count_by_user(user_id int) int {
	return 0
}

fn (r FakePackagesRepoForDelete) incr_downloads(name string) ! {}

fn (r FakePackagesRepoForDelete) create_package(package Package) ! {}

fn (r FakePackagesRepoForDelete) delete(package_id int, user_id int) ! {
	p := r.delete_calls
	unsafe {
		*p = *p + 1
	}
	if !isnil(r.last_delete_user_id) {
		q := r.last_delete_user_id
		unsafe {
			*q = user_id
		}
	}
}

fn (r FakePackagesRepoForDelete) get_recently_updated_packages() []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) get_packages_count() int {
	return 0
}

fn (r FakePackagesRepoForDelete) get_new_packages() []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) get_most_downloaded_packages() []Package {
	return []Package{}
}

fn (r FakePackagesRepoForDelete) update_package_stars(package_id int, stars int) ! {}

fn (r FakePackagesRepoForDelete) update_package_info(package_id int, name string, url string, description string) ! {
}

fn (r FakePackagesRepoForDelete) update_package_name(package_id int, name string) ! {
	if !isnil(r.renamed_to) {
		p := r.renamed_to
		unsafe {
			*p = name
		}
	}
}

// Deleting an organization package requires current repository access.
// If access can no longer be verified, the package must remain untouched.
fn test_delete_rejects_lost_org_access() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      1
				name:    'acme.somelib'
				url:     'https://github.com/acme/somelib'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(1, 42, false) or {
		assert err.msg().contains('push access')
		assert delete_calls == 0
		return
	}
	assert false, 'delete of an org package must fail once the owner has no verifiable access'
}

// Personal package deletion does not require an organization access check.
fn test_delete_allows_personal_package() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      2
				name:    'someone.somelib'
				url:     'https://github.com/someone/somelib'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(2, 42, false) or {
		assert false, 'personal package delete should not require an org/repo check: ${err}'
		return
	}
	assert delete_calls == 1
}

fn test_delete_allows_legacy_non_github_package() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      6
				name:    'someone.legacy'
				url:     'https://example.com/someone/legacy'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(6, 42, false) or {
		assert false, 'owner should be able to delete a legacy unsupported URL: ${err}'
		return
	}
	assert delete_calls == 1
}

fn test_delete_allows_legacy_owner_prefixed_package() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      7
				name:    'someone.legacy'
				url:     'https://github.com/acme/legacy'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(7, 42, false) or {
		assert false, 'owner should be able to delete legacy personal-prefix third-party GitHub package: ${err}'
		return
	}
	assert delete_calls == 1
}

// is_admin bypasses the org/repo check entirely.
fn test_delete_admin_bypasses_org_check() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      3
				name:    'acme.somelib'
				url:     'https://github.com/acme/somelib'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(3, 42, true) or {
		assert false, 'admin delete should bypass the org/repo check: ${err}'
		return
	}
	assert delete_calls == 1
}

// Admin deletion must target the package's actual owner.
fn test_admin_delete_uses_package_owner() {
	mut delete_calls := 0
	mut last_delete_user_id := -1
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:                 Package{
				id:      5
				name:    'acme.somelib'
				url:     'https://github.com/acme/somelib'
				user_id: 42
			}
			delete_calls:        &delete_calls
			last_delete_user_id: &last_delete_user_id
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(5, 7, true) or {
		assert false, 'admin delete should succeed regardless of who owns the package: ${err}'
		return
	}
	assert delete_calls == 1
	assert last_delete_user_id == 42
}

// Reject non-owners before performing any repository access check.
fn test_delete_rejects_non_owner_before_repo_check() {
	mut delete_calls := 0
	u := UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:          Package{
				id:      4
				name:    'acme.somelib'
				url:     'https://github.com/acme/somelib'
				user_id: 42
			}
			delete_calls: &delete_calls
		}
		users:         FakeUsersRepoForDelete{
			owner: User{
				id:           42
				username:     'someone'
				github_token: ''
			}
		}
		organizations: FakeOrganizationsRepoForDelete{}
	}

	u.delete(4, 99, false) or {
		assert err.msg().contains('permission')
		assert !err.msg().contains('push access')
		assert delete_calls == 0
		return
	}
	assert false, 'a non-owner caller must not be able to delete this package'
}

fn top_level_use_case(pkg Package, existing_names []string, renamed_to &string) UseCase {
	mut delete_calls := 0
	return UseCase{
		categories:    FakeCategoriesRepoForDelete{}
		packages:      FakePackagesRepoForDelete{
			pkg:            pkg
			delete_calls:   &delete_calls
			existing_names: existing_names
			renamed_to:     renamed_to
		}
		users:         FakeUsersRepoForDelete{}
		organizations: FakeOrganizationsRepoForDelete{}
	}
}

// Admins can drop the owner prefix so the package installs by its bare name.
fn test_make_top_level_strips_owner_prefix() {
	mut renamed_to := ''
	u := top_level_use_case(Package{ id: 7, name: 'someone.coollib' }, [], &renamed_to)
	new_name := u.make_top_level(7, User{ username: 'medvednikov', is_admin: true }) or {
		assert false, 'admin should be able to make a package top-level: ${err}'
		return
	}
	assert new_name == 'coollib'
	assert renamed_to == 'coollib'
}

fn test_make_top_level_rejects_non_admin() {
	mut renamed_to := ''
	u := top_level_use_case(Package{ id: 7, name: 'someone.coollib', user_id: 42 }, [],
		&renamed_to)
	u.make_top_level(7, User{ id: 42, username: 'someone' }) or {
		assert err.msg().contains('only admins')
		assert renamed_to == ''
		return
	}
	assert false, 'non-admins must not make packages top-level'
}

fn test_make_top_level_rejects_taken_name() {
	mut renamed_to := ''
	u := top_level_use_case(Package{ id: 7, name: 'someone.ui' }, ['ui'], &renamed_to)
	u.make_top_level(7, User{ username: 'medvednikov', is_admin: true }) or {
		assert err.msg().contains('already exists')
		assert renamed_to == ''
		return
	}
	assert false, 'must not take a bare name that is already used'
}

fn test_make_top_level_rejects_already_top_level() {
	mut renamed_to := ''
	u := top_level_use_case(Package{ id: 7, name: 'ui' }, [], &renamed_to)
	u.make_top_level(7, User{ username: 'medvednikov', is_admin: true }) or {
		assert err.msg().contains('already top-level')
		assert renamed_to == ''
		return
	}
	assert false, 'a bare package is already top-level'
}

fn test_edited_package_name_keeps_owner_prefix() {
	pkg := Package{
		name: 'someone.oldname'
	}
	assert edited_package_name(pkg, 'newname', 'someone', false) == 'someone.newname'
	assert edited_package_name(pkg, 'newname', 'acme', true) == 'acme.newname'
}

// Editing a top-level package must not re-add an owner prefix, and only admins
// may rename it.
fn test_edited_package_name_keeps_top_level_bare() {
	pkg := Package{
		name: 'ui'
	}
	assert edited_package_name(pkg, 'ui', 'vlang', true) == 'ui'
	assert edited_package_name(pkg, 'gui', 'vlang', true) == 'gui'
	assert edited_package_name(pkg, 'json', 'someone', false) == 'ui'
}

// Records category assignment calls so the use case logic can be observed.
struct CategoryAssignmentLog {
mut:
	package_id int
	ids        []int
	stats      []int
}

struct FakeCategoriesRepoForSet {
	all []Category
	log &CategoryAssignmentLog = unsafe { nil }
}

fn (r FakeCategoriesRepoForSet) add_category_to_package(category_id int, package_id int) ! {}

fn (r FakeCategoriesRepoForSet) get(slug string) !Category {
	for category in r.all {
		if category.slug == slug {
			return category
		}
	}
	return error('not found')
}

fn (r FakeCategoriesRepoForSet) get_all() ![]Category {
	return r.all
}

fn (r FakeCategoriesRepoForSet) get_category_packages(category_id int) ![]Package {
	return []Package{}
}

fn (r FakeCategoriesRepoForSet) get_package_categories(package_id int) ![]Category {
	return []Category{}
}

fn (r FakeCategoriesRepoForSet) set_package_categories(package_id int, category_ids []int) ! {
	unsafe {
		log := r.log
		log.package_id = package_id
		log.ids = category_ids
	}
}

fn (r FakeCategoriesRepoForSet) update_category_stats(category_id int) ! {
	unsafe {
		log := r.log
		log.stats << category_id
	}
}

fn categories_use_case(categories FakeCategoriesRepoForSet) UseCase {
	return UseCase{
		categories:    categories
		packages:      FakePackagesRepoForDelete{}
		users:         FakeUsersRepoForDelete{}
		organizations: FakeOrganizationsRepoForDelete{}
	}
}

// Slugs are resolved to category IDs, unknown slugs are ignored, duplicates are
// collapsed, and every category count is refreshed afterwards.
fn test_set_package_categories_resolves_slugs() {
	mut log := CategoryAssignmentLog{}
	u := categories_use_case(FakeCategoriesRepoForSet{
		all: [Category{ id: 1, slug: 'web' }, Category{ id: 2, slug: 'cli' }]
		log: &log
	})

	u.set_package_categories(42, ['web', 'missing', 'cli', 'web']) or {
		assert false, 'assigning known categories must succeed: ${err}'
		return
	}
	assert log.package_id == 42
	assert log.ids == [1, 2]
	assert log.stats == [1, 2]
}

fn test_set_package_categories_can_clear() {
	mut log := CategoryAssignmentLog{
		ids: [1, 2]
	}
	u := categories_use_case(FakeCategoriesRepoForSet{
		all: [Category{ id: 1, slug: 'web' }, Category{ id: 2, slug: 'cli' }]
		log: &log
	})

	u.set_package_categories(7, []) or {
		assert false, 'clearing categories must succeed: ${err}'
		return
	}
	assert log.package_id == 7
	assert log.ids.len == 0
	assert log.stats == [1, 2]
}

fn test_is_valid_mod_name_rejects_dot_traversal_and_empty_segments() {
	assert is_valid_mod_name('..') == false
	assert is_valid_mod_name('.foo') == false
	assert is_valid_mod_name('foo.') == false
	assert is_valid_mod_name('a..b') == false
	assert is_valid_mod_name('org.sub.pkg') == true
}

fn test_parse_repo_url_rejects_traversal_userinfo_and_missing_repo() {
	for bad in [
		'https://github.com/owner',
		'https://github.com/owner/',
		'https://github.com/owner/repo/../other',
		'https://github.com/owner/repo/./sub',
		'https://github.com/user@evil.com/repo',
		'https://github.com/owner/repo with space',
		'https://github.com/owner/repo\\bad',
	] {
		if _ := parse_repo_url(bad) {
			assert false, 'expected unsafe/incomplete URL to fail: ${bad}'
		}
	}
}

fn test_validate_package_pin_integrity() {
	sha1 := '0123456789abcdef0123456789abcdef01234567'
	sha256 := '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'

	parsed := validate_package_pin(PackagePin{
		name:   'vlang.vsl'
		url:    'https://github.com/vlang/vsl.git'
		rev:    sha1
		digest: sha256
	}) or {
		assert false, 'valid pin must pass: ${err}'
		return
	}
	assert parsed.owner == 'vlang'
	assert parsed.repo_name == 'vsl'

	if _ := validate_package_pin(PackagePin{
		name: 'vlang.vsl'
		url:  'https://github.com/vlang/vsl'
		rev:  'not-a-hex-sha'
	})
	{
		assert false, 'invalid rev must be rejected'
	}

	if _ := validate_package_pin(PackagePin{
		name:   'vlang.vsl'
		url:    'https://github.com/vlang/vsl'
		digest: 'abcd'
	})
	{
		assert false, 'short digest must be rejected'
	}

	if _ := validate_package_pin(PackagePin{
		name: '../evil'
		url:  'https://github.com/vlang/vsl'
	})
	{
		assert false, 'unsafe module name must be rejected'
	}
}
