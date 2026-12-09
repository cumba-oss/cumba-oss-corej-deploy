# corej-web — the validator in a browser

The validator's browser UI (`docker.io/p300/corej-web`, nginx serving the SPA) in front of the
validation service (`docker.io/p300/corej-rest`). nginx proxies `/api`, `/v3/api-docs` and
`/swagger-ui*` to the service, so the browser sees one origin.

```bash
cp .env.example .env          # set COREJ_REST_TAG and COREJ_WEB_TAG
docker compose up -d
```

Open <http://127.0.0.1:8080/>. The service's data and its metadata store are described in
[`../corej-rest/README.md`](../corej-rest/README.md); the same `COREJ_*` settings apply here.

## Settings (`.env`)

| variable                             | default                              | meaning                                                      |
| ------------------------------------ | ------------------------------------ | ------------------------------------------------------------ |
| `COREJ_REST_TAG`, `COREJ_WEB_TAG`    | — (required)                         | the two image tags (`compose.remote-rest.yaml`: the web one) |
| `COREJ_REGISTRY`                     | `docker.io`                          | the registry                                                 |
| `WEB_PORT`                           | `8080`                               | the published nginx port, on `BIND_ADDRESS`                  |
| `BIND_ADDRESS`                       | `127.0.0.1`                          | the address the port is published on (`../README.md`)        |
| `BRAND`                              | `neutral`                            | the look (`p300` ships too)                                  |
| `COREJ_DATA`, `COREJ_CACHESEED_*`, … | see `../corej-rest/`                 | the validation service (`compose.yaml` only)                 |
| `API_UPSTREAM_URL`                   | — (required by the remote variant)   | `https://<dns-name>[:<port>]` of the REST host's TLS proxy   |
| `API_UPSTREAM_CA_FILE`               | `/etc/ssl/certs/ca-certificates.crt` | the CA bundle that certificate is verified against           |
| `API_UPSTREAM_CA_DIR`                | `./ca`                               | the host folder mounted at `/etc/cumba/upstream-ca`          |
| `WEB_SUBNET`                         | `172.28.42.0/24`                     | the remote variant's pinned network                          |

⚠ Uploads: the web image's nginx accepts up to 512 MB per request, equal to the service's
default `COREJ_MAX_UPLOAD`; above it nginx answers `413` first.

## The REST service on another host — `compose.remote-rest.yaml`

```text
browser ──https──▶ TLS proxy A ──▶ corej-web (nginx) ──https──▶ TLS proxy B ──▶ corej-rest
                   (web host)      (web host)                   (REST host)     (REST host)
```

On the **REST host**: run [`../corej-rest/`](../corej-rest/) and put a TLS-terminating proxy (B)
in front of its port, serving the API under a DNS name — a named site, e.g.
`corej-api.example.com`; a public or a private CA's certificate. Allow it from the web host only;
the service itself stays on the loopback.

On the **web host**:

```bash
cp .env.example .env
# COREJ_WEB_TAG=…  and  API_UPSTREAM_URL=https://corej-api.example.com
# a private CA: cp my-ca.crt ca/  and  API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/my-ca.crt
docker compose -f compose.remote-rest.yaml up -d
```

- nginx sends the upstream's DNS name as SNI **and** as `Host`, so B finds the API's site like any
  other request; the browser's host travels in `X-Forwarded-Host`. Use a name the certificate
  carries, never an IP address.
- The certificate is always verified: against the image's system bundle, or the CA you mounted.
  A wrong CA or name answers `502` (nginx logs `upstream SSL certificate verify error`).
- nginx resolves the name once, at start: when the REST host's address changes, restart the
  container (`docker compose -f compose.remote-rest.yaml restart`).
- The container refuses to start on a malformed `API_UPSTREAM_URL` (another scheme, a path —
  even a trailing `/` —, a query) or an empty `API_UPSTREAM_CA_FILE`, and names the problem in
  its log (`cumba upstream: …`).

## The API under its own name — `compose.split-origin.yaml`

For a corej-rest that must be served under its own hostname (its own TLS, WAF or scaling): the SPA
at `https://corej.example.com`, corej-rest at `https://corej-api.example.com`, and the browser calls
the API **directly**.

```text
browser C ──https──▶ TLS proxy A ──▶ corej-web    (the SPA, web host)
          └─https──▶ TLS proxy B ──▶ corej-rest   (the API, REST host)
```

corej-rest has no cookie and no session, so the two names need not share a site and the browser
sends no credentials.

### On the REST host

As for `compose.remote-rest.yaml` above (corej-rest on the loopback, B in front of it under a DNS
name its certificate carries), with two differences:

- **B is public**: browsers reach it, not only the web host.
- **The SPA's origin is allowed:** `COREJ_CORS_ALLOWEDORIGINS=https://corej.example.com` in the
  REST host's `.env` (exact: scheme, host and port; several comma-separated; never `*`;
  [`../corej-rest/compose.yaml`](../corej-rest/compose.yaml) passes it on). corej-rest then answers
  that origin's preflights and requests on `/api/**` — GET, POST, PATCH, DELETE — without
  credentials. ⚠ Every browser origin that reaches corej-rest through B must be listed:
  corej-rest trusts no forwarded header, so behind B each one is cross-origin to it. That is the
  `/api` fallback below (it carries the SPA's `Origin`, listed above) and, if Swagger UI is used,
  the API's own public origin: `COREJ_CORS_ALLOWEDORIGINS=https://corej.example.com,https://corej-api.example.com`.

### On the web host

```bash
cp .env.example .env
# COREJ_WEB_TAG=…, API_BASE_URL=https://corej-api.example.com
# and API_UPSTREAM_URL=https://corej-api.example.com (a private CA: as above)
docker compose -f compose.split-origin.yaml up -d
```

and TLS proxy A in front of its port.

- `API_BASE_URL` is the API's **origin** as the browser reaches it: `https://host[:port]`, nothing
  after it (one trailing `/` is dropped; a path or a query stops the container, and so does plain
  `http://` but for `localhost` / `127.0.0.1`). The container writes it into the SPA's `config.js` and the
  page's CSP `connect-src` at every start: change it and restart, nothing else.
- `API_UPSTREAM_URL` is **required**: `/api` on the SPA's own origin keeps working through this
  nginx as a fallback (SNI and `Host` are the API's name, as above).
- The container refuses to start on a malformed `API_BASE_URL`, or, while `API_BASE_URL` is set,
  on an `API_UPSTREAM_URL` that is the image's default or not `https://` — plain `http://` only
  beside a plain-http `localhost` `API_BASE_URL`, the local split test (`cumba api base: …` in its
  log).
- ⚠ The CI smoke of this shape (`ci/smoke.sh corej-web-split`) is expected red, by name, until the
  first `p300/corej-rest` image is published, like the other corej stacks.
