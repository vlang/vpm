module package

import net.http

pub struct UseCase {
pub:
	categories    CategoriesRepo    @[required]
	packages      PackagesRepo      @[required]
	users         UsersRepo         @[required]
	organizations OrganizationsRepo @[required]
	// Sends GitHub requests; tests replace it.
	fetch fn (config http.FetchConfig) !http.Response = http.fetch
}
