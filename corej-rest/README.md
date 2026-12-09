# corej-rest — the validation service alone

The coreJ CDISC validation service (`docker.io/p300/corej-rest`): the REST API under `/api` and
its OpenAPI document and Swagger UI. No browser UI — that is [`../corej-web/`](../corej-web/).

```bash
cp .env.example .env          # set COREJ_REST_TAG (../README.md, "Versions")
docker compose up -d
curl -fsS http://127.0.0.1:8080/api/info
```

Swagger UI: <http://127.0.0.1:8080/swagger-ui.html>. Logs: `docker compose logs -f corej-rest`.

## Settings (`.env`)

| variable                        | default      | meaning                                                                      |
| ------------------------------- | ------------ | ---------------------------------------------------------------------------- |
| `COREJ_REST_TAG`                | — (required) | the image tag                                                                |
| `COREJ_REGISTRY`                | `docker.io`  | the registry                                                                 |
| `COREJ_HTTP_PORT`               | `8080`       | the published port, on `BIND_ADDRESS`                                        |
| `BIND_ADDRESS`                  | `127.0.0.1`  | the address the port is published on (`../README.md`)                        |
| `COREJ_DATA`                    | `corej-data` | the data directory: a named volume, or `./corej-data` for a host directory   |
| `COREJ_CACHESEED_ENABLED`       | `false`      | `true`: seed the metadata store once at start-up                             |
| `COREJ_CACHESEED_FROMAPI`       | `false`      | `true` (with `CDISC_API_KEY`): seed from the live CDISC Library, not pickles |
| `CDISC_API_KEY`                 | empty        | seeding from the live CDISC Library only; no validation run reads it         |
| `COREJ_CACHESEED_CODETABLESDIR` | empty        | the codetable mapping files, as a path inside the container (below)          |
| `COREJ_CACHESEED_REFRESH`       | `false`      | `true` (with seeding enabled): re-seed a store that exists already, for one start-up (below) |
| `COREJ_CORS_ALLOWEDORIGINS`     | empty        | the split shape only: the SPA's exact origin(s), comma-separated (`../corej-web/README.md`) |
| `COREJ_RUNS_MAXPARALLEL`        | `2`          | runs beyond this wait as `PENDING`                                           |
| `COREJ_MAX_UPLOAD`              | `512MB`      | the upload cap                                                               |
| `JAVA_TOOL_OPTIONS`             | empty        | extra JVM options, e.g. `-Xmx2g`                                             |

## The data directory

Everything the service keeps lives under `/app/data`: the metadata store
(`metadata-cache.zip`, and its start-up seed, staged beside it), sessions with their uploaded
files, reports, the rule corpora the image seeds there on first start, and installed
dictionaries. It is always a **directory** — never bind a single file. By default it is the named
volume `corej-data`, which inherits the image's user (uid 1000). For a host directory you can
browse:

```bash
mkdir -p corej-data && sudo chown -R 1000:1000 corej-data
echo COREJ_DATA=./corej-data >> .env
```

## The metadata store

Every rule that needs CDISC Library content reads the metadata store. Nothing creates it unless
`COREJ_CACHESEED_ENABLED=true`: the service then seeds it once at start-up (from the published
pickle metadata, or with `COREJ_CACHESEED_FROMAPI=true` and a `CDISC_API_KEY` from the live CDISC
Library). Without a store every library-dependent rule is `SKIPPED`, loudly and by name. A store of
an older format is re-seeded at the next start (with seeding enabled); one written by a newer
build is left alone. The CDISC codetable rules also need the codetable mapping files: put them
into the data directory (e.g. `./corej-data/codetables`) and set
`COREJ_CACHESEED_CODETABLESDIR=/app/data/codetables` — only a start-up seed reads the folder
(`COREJ_CACHESEED_ENABLED=true`). A store that exists already is not seeded again (start-up WARNs
when the folder's files differ from those the store was seeded from): to add or change the
codetables, start once with `COREJ_CACHESEED_REFRESH=true` as well, then set it back to `false` —
while it is `true`, every start re-seeds the whole store, ignoring what it holds. The service
repository's README has the details.

## Behind a reverse proxy, or used from a browser UI on another host

Put a TLS-terminating proxy in front of the published port ([`../README.md`](../README.md),
"TLS and a reverse proxy"). A `corej-web` on another host (its `compose.remote-rest.yaml`)
reaches this service through that proxy by a DNS name the certificate carries; the proxy serves
it as an ordinary named site and passes `X-Forwarded-*` on unchanged.
