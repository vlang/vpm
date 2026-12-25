<h1 align="center">
    <a href="https://vpm.vlang.io">
        <img width='240' alt='V Package Manager' src='.github/assets/vpm.svg'>
    </a>
</h1>

<div align="center">

<!-- [Getting started][GettingStarted] -->
<!-- &ensp;|&ensp; -->
<!-- [Documentation][Docs] -->
<!-- &ensp;|&ensp; -->
<!-- [Contribute][Contribute] -->

[![Sponsor][SponsorBadge]][SponsorUrl]
[![Patreon][PatreonBadge]][PatreonUrl]
[![Discord][DiscordBadge]][DiscordUrl]
[![Twitter][TwitterBadge]][TwitterUrl]
</div>

Instantly publish your modules and install them. Use the API to interact and find out more
information about available modules. Become a contributor and enhance V with your work.
[vpm.vlang.io →][vpm]

Package pages refresh the README from the repository's default branch on the first visit after
the 24-hour cache expires. If the refresh fails, VPM continues to display the cached README.

To run it locally, just run

```bash
v install
v .
```

Don't forget to update `config.toml`: set your Postgres host, port, user, password, and dbname.

Make sure you have `libpq-dev` installed. Please refer to your OS or distribution documentation to
install it.

In order to use GitHub authentication, add GitHub client id and secret as well.

## CLI authentication API

The V CLI authenticates with opaque site tokens sent as
`Authorization: Bearer <token>`. Only SHA-256 hashes are stored in Postgres.

- `POST /api/auth/device/code`: start device flow; returns `device_code`,
  `user_code`, `verification_uri`, `expires_in`, `interval`.
- `GET /api/auth/device/token?device_code=...`: poll until approved; returns
  `access_token` once, else `authorization_pending`, `slow_down`,
  `expired_token` or `access_denied`.
- `GET /device`, `POST /device/authorize`: browser approval of a `user_code`.
- `GET /api/auth/cli/authorize`, `GET /api/auth/cli/callback`,
  `POST /api/auth/cli/token`: loopback PKCE GitHub authorization.
- `POST /api/auth/github-token`: exchange a GitHub token for a site token.
- `GET /api/me`, `DELETE /api/tokens/current`,
  `GET /api/repos/:owner/:repo/access`: identity, revocation, repo access.
- `POST /api/packages`, `PUT /api/packages/:name`: publish or update packages
  with cookie or Bearer auth; returns JSON `{"package": ...}`.

### Token security

- Site tokens are hashed at rest and issued with the `publish` scope. Cookie
  sessions keep full access; bearer tokens need `publish` for package writes and
  `/api/repos/:owner/:repo/access` (403 `{"error":"token lacks publish scope"}`).
  `/api/me` and `DELETE /api/tokens/current` accept any valid token.
- Stored GitHub OAuth access and refresh tokens are encrypted with AES-256-GCM
  (`enc:v1:` prefix). Set `[auth] token_key` in `config.toml`; otherwise a
  32-byte key is derived from `jwt.secret` and `github.client_id`. Legacy
  plaintext rows continue to work and are upgraded on token write.
- OAuth requests `read:org offline_access`. Expiring tokens are refreshed
  proactively within 5 minutes of expiry or retried once after a GitHub 401.
  GitHub Enterprise Server may omit `offline_access` refresh tokens; those
  accounts keep working without an expiry.
- Device endpoints are rate limited: `POST /api/auth/device/code` allows 10
  requests per 10 minutes per IP; `GET /api/auth/device/token` allows 120 polls
  per 15 minutes per IP and per device code. Exceeding a limit returns 429
  `{"error":"too_many_requests"}` with `Retry-After`.

### Deploying CLI authentication

1. In the GitHub OAuth app settings for the VPM site:
   - Enable the Device flow (used by `v login` over SSH/headless terminals).
   - Allow loopback redirect URIs on `127.0.0.1` for `v login --method=loopback`.
   - Set the callback URL to `https://vpm.vlang.io/oauth_cb`.
2. In `config.toml`, set `root_url`, `[github] client_id` and `secret`, and set
   `[auth] token_key` to a stable random 32-byte key (otherwise a key is derived
   from `jwt.secret` and `github.client_id`, so changing them breaks stored
   tokens). Set `is_dev = false` in production; `libpq-dev` is needed to link.
3. Deploy VPM before releasing the matching `v` CLI: `v login`, `v publish`, and
   `v registry serve` verify tokens through `https://vpm.vlang.io`. A self-hosted
   `v registry serve` can point at a different auth site with
   `VPM_REGISTRY_AUTH_SITE`; Gitly instances are detected automatically.

## Tailwind Setup
Download and install Tailwinds [Standalone CLI][tailwindCli] in your local clone.

**Linux Example**:
```bash
curl -sLO https://github.com/tailwindlabs/tailwindcss/releases/latest/download/tailwindcss-linux-x64
chmod +x tailwindcss-linux-x64
mv tailwindcss-linux-x64 tailwindcss
```
You can edit the tailwind configuration in `tailwind.config.js` and add custom css to
`static/css/index.css`.

### Watching CSS
Use the Standalone CLI to watch the css for changes
```bash
./tailwindcss -i static/css/index.css -o static/css/dist.css --watch --minify
```

### Intellisense
Use Tailwinds [CSS Intellisense][tailwindExtension] extension for VSCode to get code completion for
all tailwinds classes.

## Development database

Instance of locally installed Postgres 15 or docker container:

```bash
docker run -it \
  --name vpm-database \
  -e POSTGRES_DB=vpm \
  -e POSTGRES_USER=vpm \
  -e POSTGRES_PASSWORD=vpm \
  --mount source=vpm-data,target=/var/lib/postgresql/data \
  -p 5432:5432 \
  postgres:15
```

```sql
CREATE DATABASE vpm;
CREATE USER vpm WITH PASSWORD 'vpm';
GRANT ALL PRIVILEGES ON DATABASE vpm TO vpm;
\c vpm postgres
GRANT ALL ON SCHEMA public TO vpm;
```







<!-- Reference links -->
[vpm]: https://vpm.vlang.io
<!-- [GettingStarted]: https://vpm.vlang.io/docs/getting-started -->
<!-- [Docs]: https://vpm.vlang.io/docs -->
<!-- [Contribute]: .github/CONTRIBUTING.md -->
[tailwindCli]: https://tailwindcss.com/blog/standalone-cli
[tailwindExtension]: https://marketplace.visualstudio.com/items?itemName=bradlc.vscode-tailwindcss

<!-- Badges -->
[DiscordBadge]: https://img.shields.io/discord/592103645835821068?label=Discord&logo=discord&logoColor=white
[PatreonBadge]: https://img.shields.io/endpoint.svg?url=https%3A%2F%2Fshieldsio-patreon.vercel.app%2Fapi%3Fusername%3Dvlang%26type%3Dpatrons&style=flat
[SponsorBadge]: https://camo.githubusercontent.com/da8bc40db5ed31e4b12660245535b5db67aa03ce/68747470733a2f2f696d672e736869656c64732e696f2f7374617469632f76313f6c6162656c3d53706f6e736f72266d6573736167653d254532253944254134266c6f676f3d476974487562
[TwitterBadge]: https://img.shields.io/badge/follow-%40v_language-1DA1F2?logo=twitter&style=flat&logoColor=white&color=1da1f2

<!-- Socials -->
[DiscordUrl]: https://discord.gg/vlang
[PatreonUrl]: https://patreon.com/vlang
[SponsorUrl]: https://github.com/sponsors/medvednikov
[TwitterUrl]: https://twitter.com/v_language
