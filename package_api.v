module main

import net.http
import veb
import lib.log

fn form_has_category_fields(ctx &Context) bool {
	for key in ctx.form.keys() {
		if key.starts_with('category_') {
			return true
		}
	}
	return false
}

fn api_form_value(ctx &Context, keys ...string) string {
	for key in keys {
		if val := ctx.form[key] {
			if val != '' {
				return val
			}
		}
	}
	return ''
}

fn api_package_error_status(msg string) http.Status {
	lower := msg.to_lower()
	if lower.contains('permission') || lower.contains('push access') || lower.contains('own account') {
		return .forbidden
	}
	if lower.contains('already been submitted') {
		return .conflict
	}
	if lower.contains('does not exist (404)') {
		return .not_found
	}
	return .bad_request
}

@['/api/packages'; post]
pub fn (app &App) api_create_package(mut ctx Context) veb.Result {
	api_require_publish_scope(ctx) or {
		if err.msg() == 'token lacks publish scope' {
			return api_json_error(mut ctx, .forbidden, err.msg())
		}
		return api_json_error(mut ctx, .unauthorized, err.msg())
	}

	name := api_form_value(ctx, 'name')
	vcs_url := api_form_value(ctx, 'url', 'vcsUrl')
	description := api_form_value(ctx, 'description')
	pkg := app.packages().create(name, vcs_url, description, ctx.cur_user) or {
		return api_json_error(mut ctx, api_package_error_status(err.msg()), err.msg())
	}

	categories := app.packages().get_categories() or { [] }
	app.packages().set_package_categories(pkg.id, selected_category_slugs(ctx, categories)) or {
		log.error()
			.add('error', err.str())
			.add('package_id', pkg.id)
			.msg('error assigning package categories')
	}
	ctx.res.set_status(.created)
	return ctx.json({
		'package': pkg
	})
}

@['/api/packages/:name'; put]
pub fn (app &App) api_update_package(mut ctx Context, name string) veb.Result {
	api_require_publish_scope(ctx) or {
		if err.msg() == 'token lacks publish scope' {
			return api_json_error(mut ctx, .forbidden, err.msg())
		}
		return api_json_error(mut ctx, .unauthorized, err.msg())
	}

	pkg := app.packages().get(name) or {
		return api_json_error(mut ctx, .not_found, 'package not found')
	}
	if !(ctx.cur_user.is_admin || ctx.cur_user.id == pkg.user_id) {
		return api_json_error(mut ctx, .forbidden, 'you do not have permission to edit this package')
	}

	// The edit form submits the short package name; accept a full `owner.name`
	// value as well so CLI clients can echo the stored name back.
	short_name := if pkg.is_top_level() { pkg.name } else { pkg.name.all_after_first('.') }
	mut new_name := api_form_value(ctx, 'name')
	if new_name == '' {
		new_name = short_name
	} else if !pkg.is_top_level() && (new_name == pkg.name || new_name.contains('.')) {
		new_name = new_name.all_after_first('.')
	}
	new_url := api_form_value(ctx, 'url', 'vcsUrl')
	new_description := api_form_value(ctx, 'description')

	updated := app.packages().update_package_for_api(pkg, new_name, new_url, new_description,
		ctx.cur_user) or {
		return api_json_error(mut ctx, api_package_error_status(err.msg()), err.msg())
	}

	// A web edit form always names its category checkboxes, so an empty
	// selection clears categories. API clients that omit them (such as
	// `v publish`) keep the existing categories intact.
	if form_has_category_fields(ctx) {
		categories := app.packages().get_categories() or { [] }
		app.packages().set_package_categories(updated.id, selected_category_slugs(ctx, categories)) or {
			log.error()
				.add('error', err.str())
				.add('package_id', updated.id)
				.msg('error assigning package categories')
		}
	}
	ctx.res.set_status(.ok)
	return ctx.json({
		'package': updated
	})
}

@['/api/packages/id/:package_id'; delete]
pub fn (app &App) delete_package(mut ctx Context, package_id int) veb.Result {
	if !ctx.is_logged_in() {
		ctx.res.set_status(.unauthorized)
		return ctx.json({
			'error': 'you must be logged in to delete a package'
		})
	}

	app.packages().delete(package_id, ctx.cur_user.id, ctx.cur_user.is_admin) or {
		return ctx.not_found()
	}

	return ctx.ok('ok')
}

@['/api/packages/:name']
pub fn (mut app App) get_package_by_name(mut ctx Context, name string) veb.Result {
	package := app.packages().get(name) or { return ctx.json('404') }

	return ctx.json(package)
}

@['/api/packages/:name/incr_downloads'; post]
pub fn (mut app App) incr_downloads(mut ctx Context, name string) veb.Result {
	app.packages().incr_downloads(name) or { return ctx.json('404') }

	return ctx.ok('ok')
}

// TODO: Delete jsmod and delete_package_deprecated some time after V is updated to use the new API endpoints

@['/jsmod/:name']
pub fn (mut app App) jsmod_deprecated(mut ctx Context, name string) veb.Result {
	log.info()
		.add('name', name)
		.msg('jsMOD')

	package := app.packages().get(name) or { return ctx.json('404') }
	return ctx.json(package)
}

@['/delete_package/:package_id'; post]
pub fn (mut app App) delete_package_deprecated(mut ctx Context, package_id int) veb.Result {
	return app.delete_package(mut ctx, package_id)
}
