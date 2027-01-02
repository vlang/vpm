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

`v login` gets a site token with the OAuth device flow, and sends it as
`Authorization: Bearer <token>`.

- `POST /api/auth/device/code` starts a login. It returns `device_code`, `user_code`,
  `verification_uri`, `expires_in` and `interval`.
- `GET /device` shows a form for the `user_code`. The user logs in with GitHub and approves it.
- `GET /api/auth/device/token?device_code=...` is polled every `interval` seconds. It returns
  `access_token`, `token_type`, `username` and `expires_in` once. Until then, it returns status 400
  with the `error` `authorization_pending`, `slow_down`, `expired_token` or `access_denied`.
- `GET /api/me` returns the `id`, `username` and `is_admin` of the user.
- `DELETE /api/tokens/current` revokes the token that it is called with.
- `GET /api/repos/:owner/:repo/access` returns `{"push": true}` if the user can push to the GitHub
  repository.
- `POST /api/packages` and `PUT /api/packages/:name` publish and update a package. The form fields
  are `name`, `url`, `description` and `category_<slug>=1`. They return `{"package": ...}`.

Errors are returned as `{"error": "..."}`.

Site tokens expire after 30 days, and only their SHA-256 hashes are stored. They are issued with the
`publish` scope, which the repository and package routes require. The other routes of this list that
need a user accept any valid token. The web pages, including the approval of a device code, and the
deletion of packages accept only the cookie session of a browser.

A client can start 10 logins in 10 minutes, and a user can submit 10 codes in 10 minutes. Above a
limit the status is 429, with a `Retry-After` header. The limits are kept in memory.

### Configuration

Set `root_url` in `config.toml` to the public URL of the site. It is used for `verification_uri`,
and cookies are marked `Secure` if it starts with `https://`. To log in on a local server, set it
to the `http://` URL that you open. The callback URL of the GitHub OAuth app must be
`<root_url>/oauth_cb`.

If the site runs behind a reverse proxy, list the IP addresses of the proxy. Otherwise all
clients share the login limit of the proxy's address:

```toml
[http]
port = 8081
trusted_proxies = ["127.0.0.1"]
```

The proxy must append the client address to `X-Forwarded-For`, and must not pass on
`CF-Connecting-IP` and `X-Real-Ip` headers that clients send.

VPM stores the GitHub token of each user, to check access to organization repositories. By default
it is stored in Postgres as plain text. To encrypt it with AES-256-GCM, set a key of 64
hexadecimal characters, for example the output of `openssl rand -hex 32`:

```toml
[auth]
token_key = "..."
```

Tokens that are already stored stay in plain text until their user logs in again. Encryption does
not help if an attacker can read both the database and `config.toml`. If the key is changed, removed
or lost, or if GitHub no longer accepts a stored token, users have to log in to VPM again before
they can publish packages of an organization.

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
