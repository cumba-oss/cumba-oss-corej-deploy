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
| `WEB_PORT`                           | `8080`                               | the published nginx port, on `127.0.0.1` only                |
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
