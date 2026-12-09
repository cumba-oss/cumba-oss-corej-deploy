# rule-editor — the coreJ rule editor

The rule editor's browser UI (`docker.io/p300/corej-rule-editor-web`, nginx serving the SPA) in
front of its REST app (`docker.io/p300/corej-rule-editor-rest`). nginx proxies `/api`,
`/v3/api-docs` and `/swagger-ui*` to the REST app, so the browser sees one origin: the session
cookie and the CSRF token need no cross-site handling. One instance edits **one** git repository
of rules on **one** forge; every user logs in with a personal access token of that forge.

```bash
cp .env.example .env          # set both tags, then the repository and forge (below)
docker compose up -d
docker compose logs -f rule-editor-rest      # "Started RuleEditorApplication"
```

Open <http://127.0.0.1:8080/>.

⚠ **The session cookie is `Secure`** — the forge token lives in the session. Browsers send it to
`http://localhost`, so a trial on the same machine works as it is. To serve other machines, put a
TLS-terminating reverse proxy in front of the port ([`../README.md`](../README.md), "TLS and a
reverse proxy"); plain HTTP to anything but localhost is not supported. `COOKIE_SECURE=false` is
a trial opt-out for a throw-away instance only, never with real tokens.

## Settings (`.env`)

| variable                                                                              | default                                                      | meaning                                                                                               |
| ------------------------------------------------------------------------------------- | ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------- |
| `COREJ_RULE_EDITOR_REST_TAG`, `COREJ_RULE_EDITOR_WEB_TAG`                             | — (required)                                                 | the two image tags (`compose.remote-rest.yaml`: the web one)                                          |
| `COREJ_REGISTRY`                                                                      | `docker.io`                                                  | the registry                                                                                          |
| `WEB_PORT`                                                                            | `8080`                                                       | the published nginx port, on `BIND_ADDRESS`                                                           |
| `BIND_ADDRESS`                                                                        | `127.0.0.1`                                                  | the address the port is published on; `0.0.0.0` for a TLS proxy on another machine (then trust it, below)|
| `BRAND`                                                                               | `neutral`                                                    | the look (`p300` ships too)                                                                           |
| `EDITOR_REPOSITORY_URL`                                                               | `https://github.com/cumba-oss/cumba-oss-corej-rules.git`     | the rule repository this instance edits                                                               |
| `EDITOR_FORGE_TYPE`, `EDITOR_FORGE_API_URL`                                           | `github`, `https://api.github.com`                           | the forge hosting it (`gitea` with its `…/api/v1` too)                                                |
| `EDITOR_ANONYMOUS_ENABLED`                                                            | `false`                                                      | anonymous read: the default branch, read-only, without a login (a public repository only)             |
| `EDITOR_STORE_SEED_TYPE`                                                              | `GITHUB_PKL`                                                 | how the metadata store is seeded on the first start (`API`, `NONE`)                                   |
| `EDITOR_STORE_SEED_PKL_TAG`, `EDITOR_STORE_SEED_API_KEY`                              | `v0.17.1`, empty                                             | the pickle tag; the CDISC Library API key for `API`                                                   |
| `EDITOR_WORKSPACE_MAX_COUNT`, `EDITOR_WORKSPACE_MAX_BYTES`                            | `50`, `0` (no byte limit)                                    | the cap on author workspaces — "Storage and retention" below                                          |
| `EDITOR_WORKSPACE_EVICT_IDLE`                                                         | `PT1H`                                                       | a workspace used within this time is never evicted for another author                                 |
| `EDITOR_WORKSPACE_RETENTION_CLEAN`                                                    | `P1D`                                                        | a workspace without unsaved work is deleted after this long without use                               |
| `EDITOR_WORKSPACE_RETENTION_WITH_WORK`                                                | `P7D`                                                        | ⚠ a workspace WITH unsaved work is deleted after this long without use; the work is lost              |
| `EDITOR_SHARED_STORE_MAX_AGE`, `EDITOR_SHARED_STORE_MIN_FETCH_INTERVAL`               | `PT1M`, `PT30S`                                              | how fresh a login wants the shared store; a second fetch within the interval is not sent              |
| `EDITOR_SHARED_STORE_REPROBE_INTERVAL`, `EDITOR_SHARED_STORE_PROBE_GRACE`             | `PT5M`, `PT30M`                                              | how often read access is re-checked on the forge; how long a forge outage is bridged                  |
| `EDITOR_SHARED_STORE_WARN_PACKS`                                                      | `200`                                                        | the log warns when the shared store holds more pack files                                             |
| `JAVA_OPTS`, `EDITOR_RUN_MAX_HEAP`, `EDITOR_RUN_MAX_CONCURRENT`, `EDITOR_RUN_TIMEOUT` | `-Xmx1g`, `1g`, `2`, `PT60S`                                 | memory: the API JVM, and each run's own child JVM                                                     |
| `EDITOR_LIMITS_MAX_EDIT_SESSIONS`, `EDITOR_LIMITS_MAX_READ_ONLY_SESSIONS`             | `0`, `0` (no limit)                                          | concurrent logged-in sessions per mode — "Session limits" below                                       |
| `EDITOR_LIMITS_MAX_SESSIONS_PER_USER`                                                 | `0` (no limit)                                               | logged-in sessions one user may hold, both modes together                                             |
| `EDITOR_LIMITS_READ_ONLY_SESSION_TIMEOUT`                                             | `0` (the session timeout, 8 h)                               | how long an idle read-only session lives                                                              |
| `EDITOR_LIMITS_EVICT_IDLE_SESSION`                                                    | `15m`                                                        | an edit session idle this long may be ended for a new edit login at the cap                           |
| `COOKIE_SECURE`                                                                       | `true`                                                       | see the warning above                                                                                 |
| `EDITOR_SUBNET`, `EDITOR_TRUSTED_PROXIES`                                             | `172.28.40.0/24`; the trust list defaults to `EDITOR_SUBNET` | the compose network and the trust list — a set trust list must name the subnet                        |
| `EDITOR_CORS_ALLOWEDORIGINS`                                                          | empty (no cross-origin request answered)                     | the split shape only: the SPA's exact origin(s), comma-separated ("The API under its own name" below) |

**Anonymous read** (`EDITOR_ANONYMOUS_ENABLED=true`, a public repository only): visitors without a login open the
editor read-only on the default branch — browse, search, run a rule against a scenario, export packages — and log in
from there to save (what they edited is kept). Per-client limits apply to anonymous searches, runs and exports. A
probe that gets no answer from the forge keeps the mode; a repository that turns private switches it off, and it
comes back when the repository is public again. Since rule editor
0.3.0 (REST and web); with older images the web app opens on the login page.

The metadata store (CDISC Library content for analysis, completion and runs) is seeded by the
REST app itself on the first start, in the background; the editor works meanwhile and says so.

**Session limits** — the caps bound how many logged-in sessions the REST app serves at once (each
holds its forge token in memory and re-checks read access on the forge); `0` means no limit, and only logged-in sessions count (anonymous reads never do). A read-only login
beyond its cap is refused (`503 SESSIONS_FULL`); an edit login at its cap ends the least recently
used edit session idle for `EDITOR_LIMITS_EVICT_IDLE_SESSION`, else is refused too; a user beyond
`EDITOR_LIMITS_MAX_SESSIONS_PER_USER` loses their own least recently used other session. Whenever
`EDITOR_LIMITS_MAX_EDIT_SESSIONS` is set, set `EDITOR_LIMITS_MAX_SESSIONS_PER_USER` too: without it
one author's extra logins (several browsers or devices) fill the edit cap and end other authors'
idle sessions. A user
whose session was ended is asked for the token again and keeps the unsaved edits in the browser
tab. Set `EDITOR_LIMITS_READ_ONLY_SESSION_TIMEOUT` (e.g. `30m`) so abandoned read-only sessions
free their slot sooner than the 8 h session timeout. ⚠ Ending an author's last session counts as
logging out: the workspace then falls under "Storage and retention" as after a timeout.

## Storage and retention

Everything the REST app keeps per repository lives on the `workspaces` volume:

- **`.store.git` — the shared object store.** One bare repository with every branch and tag,
  fetched with the token of whoever asks (none for a public repository; no token is stored). **A
  user who only reads — whatever their rights — costs no disk**: they read branches and tags
  straight out of it. A login creates nothing.
- **`<forge user id>/` — an author's workspace**, made by the author's first save. It holds the
  repository's files once and borrows the history from `.store.git`.
- ⛔ **`.store.git` is not a cache.** Never delete it, and never run `git gc` / `git repack` in it,
  while any workspace directory exists: the workspaces borrow its objects, and either corrupts
  every one of them. To start over, remove the whole `workspaces` volume. It only grows (it keeps
  everything ever fetched); the log reports its size at every retention sweep and warns above
  `EDITOR_SHARED_STORE_WARN_PACKS` pack files.
- **The cap** — at most `EDITOR_WORKSPACE_MAX_COUNT` author workspaces (default 50). At the cap an
  author's first save evicts the least recently used workspace that holds no unsaved work, was
  idle for `EDITOR_WORKSPACE_EVICT_IDLE` and whose user is not logged in; when there is none, the
  save is refused and the edits stay in the author's browser tab until there is room.
- **Retention** — a workspace without unsaved work is deleted after
  `EDITOR_WORKSPACE_RETENTION_CLEAN` (1 day) without use and comes back with the next save.
  **A workspace with unsaved (uncommitted or unpushed) work is deleted after 7 days without use;
  that work is lost. Push your work to keep it.** (`EDITOR_WORKSPACE_RETENTION_WITH_WORK`; there
  is no backup. `0` never deletes unsaved work.) The author is told at the next login which
  branches and how many files were lost. A workspace whose user is logged in is never deleted.

All of these settings are **read when the REST app starts**: change `.env`, then
`docker compose up -d`.

**Upgrading from an image that cloned the repository for every login:** once, right after the
first fetch of the shared store (with a private repository: the first login after the upgrade),
the REST app deletes every old per-user clone that is clean and holds only commits that were on
the forge — the read-only users' clones in full — and logs which workspaces it kept because they
hold work. Those then fall under `EDITOR_WORKSPACE_RETENTION_WITH_WORK`, **counted from the
upgrade**: the kept workspaces are marked as used at that moment, and no workspace is deleted for
its age before this clean-up ran — so no work from before the upgrade goes without those 7 days.
An installation that had switched the old retention off (`editor.workspace.retention-days: 0`,
"never delete") keeps that meaning for unsaved work as long as it still sets that key and does not
set the new one; this stack always passes `EDITOR_WORKSPACE_RETENTION_WITH_WORK` (default `P7D`),
so set it to `0` here to keep unsaved work for ever.

## nginx must be trusted — in every shape

nginx sends the REST app's own name as `Host` (`rule-editor-rest:8081`, so that a proxy in front
of a remote REST app finds the API's site) and the browser's scheme and host, port included, in
`X-Forwarded-Proto` / `X-Forwarded-Host`. The REST app believes those only from a peer in
`EDITOR_TRUSTED_PROXIES`, and its CORS check compares them with the browser's `Origin`: an
untrusted nginx makes every login answer `403 Invalid CORS request` — plain `http://localhost`
included. `compose.yaml` trusts exactly its pinned network, where nginx lives. A client inside a
trusted block cannot be told from a proxy, so never trust a wider range.

## The REST app on another host — `compose.remote-rest.yaml`

```text
browser C ──https──▶ TLS proxy A ──▶ rule-editor-web ──https──▶ TLS proxy B ──▶ rule-editor-rest
                     (web host)      (nginx, web host)          (REST host)     (REST host)
```

### On the REST host

1. Run the REST app with its port on the loopback, for B only — e.g. `compose.yaml` with a
   `compose.override.yaml` beside it, started as `docker compose up -d rule-editor-rest`:

   ```yaml
   services:
     rule-editor-rest:
       ports:
         - "127.0.0.1:8081:8081"
       environment:
         # B's network (the REST host's Docker gateway is inside the pinned subnet), the web
         # host's address as B sees it, and the web host's Docker network (WEB_SUBNET there):
         EDITOR_TRUSTED_PROXIES: "172.28.40.0/24,203.0.113.10/32,172.28.41.0/24"
   ```

2. Put a TLS-terminating proxy (B) in front of `127.0.0.1:8081`, serving the API as an ordinary
   **named site** under a DNS name its certificate carries, e.g. `editor-api.example.com`. Allow
   it from the web host only. B must pass the web nginx's `X-Forwarded-Proto` / `-Host` / `-Port`
   on **unchanged** and accept them from the web host only — they carry the browser's origin,
   which the CORS check compares. (The rule "overwrite the scheme, drop a client's forwarded host"
   is a one-hop rule: here B's client is the web nginx, which already applied it on the browser's
   side.)

   - **Caddy** — name the web host in `trusted_proxies`; otherwise Caddy replaces
     `X-Forwarded-Host` with the incoming `Host` (the API's name) and every login answers `403`:

     ```caddyfile
     {
         servers {
             trusted_proxies static 203.0.113.10/32
         }
     }
     editor-api.example.com {
         reverse_proxy 127.0.0.1:8081
     }
     ```

   - **nginx** — no `proxy_set_header X-Forwarded-Host` / `X-Forwarded-Proto` lines of its own
     (its default passes them on); restrict the site to the web host:

     ```nginx
     server {
         listen 443 ssl;
         server_name editor-api.example.com;
         allow 203.0.113.10;
         deny all;
         location / {
             proxy_pass http://127.0.0.1:8081;
             proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
             client_max_body_size 4m;
         }
     }
     ```

   - **Traefik** — the entry point's `forwardedHeaders.trustedIPs` names the web host.

3. **`EDITOR_TRUSTED_PROXIES`** must name every hop between the client and the REST app, or every
   client is keyed as the same address (one shared login and anonymous rate-limit bucket). Each
   nginx and proxy appends its peer to `X-Forwarded-For`: the REST app receives
   `X-Forwarded-For: C, G, W` from B, where G is the web host's Docker network gateway (A reaches
   the web container through it) and W the web host as B sees it. So the list names **B** (here:
   the REST host's Docker gateway, inside the pinned `172.28.40.0/24`), **W** and **the web host's
   pinned network** (`WEB_SUBNET`, default `172.28.41.0/24`). ⚠ That private range must not
   overlap a network of the REST host — change `WEB_SUBNET` on the web host and this list together.
   Nothing beyond these hops may reach the REST app.

### On the web host

```bash
cp .env.example .env
# COREJ_RULE_EDITOR_WEB_TAG=…  and  API_UPSTREAM_URL=https://editor-api.example.com
# a private CA: cp my-ca.crt ca/  and  API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/my-ca.crt
docker compose -f compose.remote-rest.yaml up -d
```

and TLS proxy A in front of its port, as for the same-host stack ([`../README.md`](../README.md)).

- nginx sends the upstream's DNS name as SNI **and** as `Host`; use a name the certificate
  carries, never an IP address. The certificate is always verified (the image's system bundle,
  or the CA you mounted); a wrong CA or name answers `502` (`upstream SSL certificate verify
error` in nginx's log).
- nginx resolves the name once, at start: when the REST host's address changes, restart the
  container.
- The container refuses to start on a malformed `API_UPSTREAM_URL` (another scheme, a path —
  even a trailing `/` —, a query) or an empty `API_UPSTREAM_CA_FILE` (`cumba upstream: …` in its
  log).

## The API under its own name — `compose.split-origin.yaml`

For an API that must be served under its own hostname (its own TLS, WAF or scaling): the SPA at
`https://editor.example.com`, the REST app at `https://editor-api.example.com`, and the browser
calls the API **directly**.

```text
browser C ──https──▶ TLS proxy A ──▶ rule-editor-web    (the SPA, web host)
          └─https──▶ TLS proxy B ──▶ rule-editor-rest   (the API, REST host)
```

⛔ The two names must be **sibling subdomains of one site** (`*.example.com`). A cross-site pair
cannot work: the session cookie is `SameSite=Lax` and the CSRF token is bound to the session.

### On the REST host

As for `compose.remote-rest.yaml` above (the REST app on the loopback, B in front of it under a
DNS name its certificate carries), with three differences:

- **B is public**: browsers reach it, not only the web host. An ordinary TLS proxy is right
  here — it overwrites `X-Forwarded-Proto` and drops a client's `X-Forwarded-Host` / `-Port`,
  as for the same-host stack ([`../README.md`](../README.md)).
- **The SPA's origin is allowed:** `EDITOR_CORS_ALLOWEDORIGINS=https://editor.example.com` in the
  REST host's `.env` (exact: scheme, host and port; several comma-separated; `compose.yaml` passes
  it to the REST app). The REST app then answers that origin's preflight and credentialed
  requests.
- ⛔ **No cookie domain** (`server.servlet.session.cookie.domain` /
  `SERVER_SERVLET_SESSION_COOKIE_DOMAIN`): only the API host needs the session cookie, and the
  host-only cookie it sets rides on the SPA's same-site credentialed requests. A domain would
  send the cookie that holds the forge token to every `*.example.com` host.

`EDITOR_TRUSTED_PROXIES` names B. For the `/api` fallback below to count each client on its
own (logins and anonymous runs are rate-limited per client), add the web host and its network
as in step 3 above and let B trust the web host's forwarded headers; without that, those
requests share one key.

### On the web host

```bash
cp .env.example .env
# COREJ_RULE_EDITOR_WEB_TAG=…, API_BASE_URL=https://editor-api.example.com
# and API_UPSTREAM_URL=https://editor-api.example.com (a private CA: as above)
docker compose -f compose.split-origin.yaml up -d
```

and TLS proxy A in front of its port.

- `API_BASE_URL` is the API's **origin** as the browser reaches it: `https://host[:port]`, nothing
  after it (one trailing `/` is dropped; a path or a query stops the container, and so does plain
  `http://` but for `localhost` / `127.0.0.1`). The container writes it into the SPA's `config.js` and the
  page's CSP `connect-src` at every start: change it and restart, nothing else.
- `API_UPSTREAM_URL` is **required**: `/api` on the SPA's own origin keeps working through this
  nginx as a fallback (SNI and `Host` are the API's name, as above). Whether B passes the web
  host's `X-Forwarded-Host` on or overwrites it, the REST app accepts the request — same-origin
  in the first case, the allowed SPA origin in the second.
- The container refuses to start on a malformed `API_BASE_URL`, or, while `API_BASE_URL` is set,
  on an `API_UPSTREAM_URL` that is the image's default or not `https://` — plain `http://` only
  beside a plain-http `localhost` `API_BASE_URL`, the local split test (`cumba api base: …` in its
  log).
