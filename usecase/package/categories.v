module package

import entity { Category, Package }
import arrays

pub interface CategoriesRepo {
	add_category_to_package(category_id int, package_id int) !
	get(slug string) !Category
	get_all() ![]Category
	get_category_packages(category_id int) ![]Package
	get_package_categories(package_id int) ![]Category
	set_package_categories(package_id int, category_ids []int) !
	update_category_stats(category_id int) !
}

pub fn (u UseCase) get_category(slug string) !Category {
	return u.categories.get(slug)
}

pub fn (u UseCase) get_categories() ![]Category {
	return u.categories.get_all()!
}

pub fn (u UseCase) get_category_packages(category_slug string) ?[]Package {
	cats := u.categories.get_all() or { return none }

	category := arrays.find_first(cats, fn [category_slug] (elem Category) bool {
		return category_slug == elem.slug
	}) or { return [] }

	return u.categories.get_category_packages(category.id) or { [] }
}

pub fn (u UseCase) get_package_categories(package_id int) ?[]Category {
	return u.categories.get_package_categories(package_id) or { [] }
}

pub fn (u UseCase) add_category_to_package(category_id int, package_id int) ! {
	u.categories.add_category_to_package(category_id, package_id)!
	u.categories.update_category_stats(category_id)!
}

// set_package_categories replaces a package's categories using their slugs.
// Unknown slugs are ignored, duplicates are collapsed, and the package count of
// every category is refreshed afterwards.
pub fn (u UseCase) set_package_categories(package_id int, category_slugs []string) ! {
	categories := u.categories.get_all()!
	mut slug_to_id := map[string]int{}
	for category in categories {
		slug_to_id[category.slug] = category.id
	}
	mut category_ids := []int{cap: category_slugs.len}
	mut seen_ids := map[int]bool{}
	for slug in category_slugs {
		id := slug_to_id[slug] or { continue }
		if id !in seen_ids {
			seen_ids[id] = true
			category_ids << id
		}
	}

	u.categories.set_package_categories(package_id, category_ids)!
	for category in categories {
		u.categories.update_category_stats(category.id)!
	}
}
