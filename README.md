# cumba-oss-corej-deploy

Ready-to-run [Docker Compose](https://docs.docker.com/compose/) stacks for the published coreJ
service images on Docker Hub (`docker.io/p300/…`). Nothing is built here: every stack pulls
images by an explicit tag. To build the services from source, use the `docker-compose.yml` of
the service repositories instead (developer tools).

| folder                         | what runs                                                                                                     | for                                                                      |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| [`corej-rest/`](corej-rest/)   | `corej-rest` — the CDISC validation service: REST API + Swagger UI, no browser UI                             | scripts, CI pipelines, other programs                                    |
| [`corej-web/`](corej-web/)     | `corej-web` (the validator's browser UI, nginx) in front of `corej-rest` — `compose.yaml`                     | people validating study data in a browser                                |
|                                | `corej-web` alone, its API on another host over HTTPS — `compose.remote-rest.yaml`                            | a UI host apart from the validation host                                 |
|                                | `corej-web` alone, the browser calling `corej-rest` at its own name — `compose.split-origin.yaml`             | an API under its own hostname (its own TLS, WAF or scaling)              |
| [`rule-editor/`](rule-editor/) | `corej-rule-editor-web` (browser UI, nginx) in front of `corej-rule-editor-rest` — `compose.yaml`             | people writing and testing coreJ rules against a git repository of rules |
|                                | `corej-rule-editor-web` alone, its REST app on another host over HTTPS — `compose.remote-rest.yaml`           | a UI host apart from the REST host                                       |
|                                | `corej-rule-editor-web` alone, the browser calling the REST app at its own name — `compose.split-origin.yaml` | an API under its own hostname (its own TLS, WAF or scaling)              |

There is no all-in-one stack: the validator and the rule editor are two products, each behind its
own port. The command-line validator has no image; it ships as a release archive.

## Quick start

```bash
git clone https://github.com/cumba-oss/cumba-oss-corej-deploy.git
cd cumba-oss-corej-deploy/corej-web        # or corej-rest/, rule-editor/
cp .env.example .env                       # then edit .env: the tags first
docker compose up -d                       # Podman: podman-compose up -d
```

Open <http://127.0.0.1:8080/> (`corej-rest/`: <http://127.0.0.1:8080/swagger-ui.html>). Stop with
`docker compose down`; the data volumes survive (`down -v` deletes them). Each folder's README
lists its settings.

## Versions

Every image is pinned by an explicit tag in `.env` — there is no default and no `latest`: a stack
pairs two images that are versioned independently (a release number of `corej-rest` names nothing
in `corej-web`), so each has its own variable (`COREJ_REST_TAG`, `COREJ_WEB_TAG`,
`COREJ_RULE_EDITOR_REST_TAG`, `COREJ_RULE_EDITOR_WEB_TAG`). Without a `.env`, compose stops at once
naming the missing tag.

- The `.env.example` files pin tags known to work together. This repository is tagged with each
  coreJ release, so a checkout of a tag pins the images of that release.
- The pins are release tags `X.Y.Z`: corej-rest 0.5.0 and corej-web 0.2.0; the rule editor's
  service and web app 0.3.0.
- The tags of an image: `X.Y.Z` per release, `X.Y.Z-SNAPSHOT` (moves with main) and `sha-<7>`
  (immutable) per push to main — see each service repository's README, § Container image.

## Common settings

| variable         | default     | meaning                                                                                             |
| ---------------- | ----------- | --------------------------------------------------------------------------------------------------- |
| `COREJ_REGISTRY` | `docker.io` | the registry every image is pulled from — a private mirror registry works too, after `docker login` |
| `WEB_PORT`       | `8080`      | the published nginx port, on `BIND_ADDRESS` (`corej-rest/`: `COREJ_HTTP_PORT`)                      |
| `BIND_ADDRESS`   | `127.0.0.1` | the address the port is published on; `0.0.0.0` for a proxy on another machine (below)              |
| `BRAND`          | `neutral`   | the look of a browser UI (`p300` ships too; your own brand is mounted, see the web repos' docs)     |

A private mirror registry also needs the matching tags of its images.

## TLS and a reverse proxy

Every stack publishes plain HTTP on the **loopback only** (`127.0.0.1`) by default. To serve other machines,
put a TLS-terminating reverse proxy in front of that port — on the host, or on another machine with
`BIND_ADDRESS=0.0.0.0` (or the host's address on the proxy's network) in `.env`. ⚠ The port is then plain HTTP on
the network: let only the proxy reach it (a firewall rule), and in `rule-editor/` add the proxy's address to
`EDITOR_TRUSTED_PROXIES` (next to the subnet), or every client is keyed as the proxy — one shared login and
anonymous rate-limit bucket. An IPv6 address needs brackets (`[::]`). The proxy must:

- **overwrite** `X-Forwarded-Proto` with its own scheme (`https`) and append the client to
  `X-Forwarded-For`;
- keep `Host` as the browser sent it, port included (or set `X-Forwarded-Host` with the port);
- **drop** a client's `X-Forwarded-Host` / `X-Forwarded-Port`.

Caddy:

```caddyfile
editor.example.com {
    reverse_proxy 127.0.0.1:8080 {
        header_up -X-Forwarded-Port
    }
}
```

nginx:

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host $http_host;               # $http_host, never $host (drops the port)
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Host "";
    proxy_set_header X-Forwarded-Port "";
    client_max_body_size 512m;                      # corej-web: dataset uploads
    proxy_read_timeout 1800s;                       # corej-web: a validation run
}
```

The rule editor needs it most: its session cookie is `Secure` (browsers send it to
`http://localhost` only), and its CORS check compares the browser's `Origin` with the forwarded
scheme and host. The proxy also sets HSTS; the services do not.

### The REST service on another host

The two `compose.remote-rest.yaml` files run only the browser UI. Its nginx reaches the REST
service over HTTPS: `API_UPSTREAM_URL=https://<dns-name>[:<port>]` (one variable, scheme
included; no path — not even a trailing `/`, which would make nginx replace the `/api` prefix).
The REST images speak plain HTTP, so the REST host needs a TLS-terminating proxy of its own, and
nginx verifies its certificate (`API_UPSTREAM_CA_FILE`; a private CA's certificate goes into the
folder's `ca/`). The folders' READMEs walk through both hosts.

`rule-editor/compose.split-origin.yaml` goes one step further: the browser calls the REST app
**directly** at its own name (`API_BASE_URL`, a sibling subdomain of the SPA's), and the REST app
lists the SPA's origin in its CORS allow-list ([`rule-editor/README.md`](rule-editor/README.md)).
`corej-web/compose.split-origin.yaml` does the same for the validator: `corej-rest` lists the SPA's
origin in `COREJ_CORS_ALLOWEDORIGINS`, without credentials ([`corej-web/README.md`](corej-web/README.md)).

⚑ **Renamed:** the web images up to `corej-web` v0.1.3 and `corej-rule-editor-web` v0.1.0 read
`API_UPSTREAM=host:port`; later images refuse that variable at start-up, naming
`API_UPSTREAM_URL`.

## Licence

[MIT](LICENSE) — copy these files into your own infrastructure. The images keep their own licence
(AGPL-3.0, see each service repository).
