module package

import entity { User }

pub struct UseCase {
pub:
	categories    CategoriesRepo    @[required]
	packages      PackagesRepo      @[required]
	users         UsersRepo         @[required]
	organizations OrganizationsRepo @[required]
	// Source of decrypted, auto-refreshing GitHub OAuth tokens.
	// Defaults to a no-op provider that uses the stored token as-is.
	token_provider GitHubTokenProvider = NoopGitHubTokenProvider{}
}

struct NoopGitHubTokenProvider {}

fn (p NoopGitHubTokenProvider) valid_access_token(user User) !string {
	return user.github_token
}

fn (p NoopGitHubTokenProvider) refresh_access_token(_ User) !string {
	return error('token refresh unavailable')
}
