module main

import veb
import entity { Category }

@['/search']
pub fn (app &App) search(mut ctx Context) veb.Result {
	query := ctx.query['q']
	category := ctx.query['category']
	sort := ctx.query['sort']

	mut category_name := ''
	if category.len > 0 {
		category_name = app.packages().get_category(category) or { Category{ name: category } }.name
	}

	title := if query != '' {
		'Search Results'
	} else if category_name != '' {
		'${category_name} Packages'
	} else {
		'All Packages'
	}
	ctx.title = title + ' | vpm'
	empty_message := if category_name != '' {
		'No packages in the ${category_name} category yet.'
	} else {
		'No packages found.'
	}

	mut packages := app.packages().query(query, sort)
	if category.len > 0 {
		if cpkgs := app.packages().get_category_packages(category) {
			ids := cpkgs.map(it.id)
			packages = packages.filter(it.id in ids)
		}
	}

	return $veb.html()
}
