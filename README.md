# Varnish

[![Docker CI](https://github.com/jonbaldie/varnish/actions/workflows/docker.yml/badge.svg)](https://github.com/jonbaldie/varnish/actions/workflows/docker.yml)

Varnish is basically Redis for HTTP requests. Instead of serving identical HTTP requests and eating up resources, it caches them for as long as you like. Put it in front of your HTTP server and it intercepts everything — one of the simplest ways to make a website faster.

## Quick Start

Pull the image:

```bash
docker pull jonbaldie/varnish
```

Or clone the repo and build locally:

```bash
make
```

## Version Matrix

| Debian Version | Varnish Version |
|----------------|-----------------|
| trixie         | 7.7.0           |

## How It Works

Expose Varnish on port 80 and point it at your web server via a `vcl` config file. See the [Varnish docs](https://varnish-cache.org/docs/) for the full picture.

The standalone image embeds `/etc/varnish/default.vcl` and generates `/etc/varnish/backend.vcl`. Docker Compose uses the same backend configuration adapter and mounts only the shared cache policy.

## Runtime Configuration

The container starts `varnishd` from named runtime values instead of a single baked command string.

- `VARNISH_LISTEN` defaults to `0.0.0.0:80`
- `VARNISH_VCL` defaults to `/etc/varnish/default.vcl`
- `VARNISH_STORAGE` defaults to `malloc,1g`
- `VARNISH_EXTRA_ARGS` appends extra `varnishd` flags when you need a small escape hatch

For advanced cases, `VARNISH_START` still works as a full-command override, but it cannot be combined with the narrower `VARNISH_*` settings or checked with `--check`.

Use `/start.sh --check` to validate the runtime settings, render candidate backend configuration in scratch space, and compile the selected VCL without starting Varnish or changing live VCL files. This is the supported preflight for CI and rollout checks:

```bash
docker compose run --rm varnish /start.sh --check
```

Preflight passes the same VCL, listen address, storage and extra arguments to `varnishd` as startup. Run it in the deployment's network/DNS context so listen and backend hosts resolve the same way. Varnish's compile mode also attempts to bind the listener, so use a separate container or stop the running instance before checking its configured port. A successful check does not reserve that port for later startup.

The start interface accepts no arguments for normal startup or the single `--check` argument; unknown arguments fail with an error instead of being ignored.

Backend configuration also has named values:

- `VARNISH_BACKEND_HOST` defaults to `127.0.0.1`
- `VARNISH_BACKEND_PORT` defaults to `8080`
- `VARNISH_BACKEND_PROBE_PATH` defaults to `/`

On startup, these render a candidate backend, compile it with the selected VCL, and atomically replace `/etc/varnish/backend.vcl` only after validation succeeds. Checks never publish the candidate. Without overrides, the existing backend file is preserved. If you supply a custom `VARNISH_VCL`, keep backend wiring in that VCL instead. The embedded VCL uses a relative `backend.vcl` include so preflight can resolve the candidate without rewriting VCL.

## Restarting Varnish

This image runs `varnishd` as the container process, not as a distro service.
Do not run `sudo service varnish restart` inside the container.

A restart runs `varnishd` again with the container's existing environment and
re-reads bind-mounted files such as `cache-policy.vcl`.

To reload a mounted cache-policy change, restart the standalone container:

```bash
docker restart <container-name>
```

Or restart the Varnish service from the sample Compose file:

```bash
docker compose restart varnish
```

Restarting a container does not apply changed `VARNISH_BACKEND_*` values.
After changing those values in the Compose file, recreate the service:

```bash
docker compose up -d
```

For a standalone container, remove it and run the image again with the updated
environment:

```bash
docker rm -f <container-name>
docker run -d --name <container-name> -p 80:80 \
  -e VARNISH_BACKEND_HOST=<backend-host> \
  -e VARNISH_BACKEND_PORT=<backend-port> \
  -e VARNISH_BACKEND_PROBE_PATH=<probe-path> \
  jonbaldie/varnish:latest
```

Add any original volume, network, and port options to the new `docker run`
command. If you changed image files, rebuild first with
`docker compose up -d --build`. The image owns `/etc/varnish`, so a recreated
container uses configuration from the rebuilt image. The sample's
`cache-policy.vcl` remains a separate read-only bind mount.

## VCL Configuration

The embedded default VCL includes generated backend configuration and the shared cache policy. The repo `default.vcl` remains a standalone sample for custom VCL mounts. The shared cache policy includes:

- **Backend health probe** — 2s timeout, 5s interval, sliding window of 5 checks, threshold of 3. Override the probe path with `VARNISH_BACKEND_PROBE_PATH`.
- **Host header compliance** — rejects HTTP/1.1 requests with a missing, empty, whitespace-only, or invalid `Host` field value with 400 Bad Request (RFC 9112 §7.1, RFC 9110 §7.2); normalises valid `Host` header casing to lowercase.
- **Authorization header compliance** — passes requests carrying an `Authorization` header directly to origin, preventing authenticated responses from being cached or leaked across clients (RFC 9111 §3.5).
- **Forwarded header isolation** — includes `X-Forwarded-Host` and `X-Forwarded-Proto` in the cache key so origin responses that depend on those fields cannot cross into another forwarding variant. Their values remain available to trusted ingress proxies and origins.
- **Vary header compliance** — marks origin responses containing wildcard `Vary: *` as uncacheable hit-for-miss, preventing shared caching (RFC 9111 §4.1).
- **Zero-freshness static assets** — static-extension URLs only receive the policy TTL when the origin granted positive freshness; responses with zero freshness (`max-age=0`, `s-maxage=0`, or an `Expires` date in the past) stay hit-for-miss (RFC 9111 §5.2). An `Expires` value that is not a valid HTTP-date — the common `0`, `-1`, any unparseable string, or an HTTP-date with an invalid month, day, time, or day-of-week — and a valid Unix Epoch HTTP-date (IMF-fixdate, RFC 850, or asctime) count as already expired too (RFC 9111 §5.3) and stay hit-for-miss for **every** URL, static or not, unless `Cache-Control` supplies `max-age`/`s-maxage`, which overrides `Expires`.
- **PURGE ACL** — allows cache purging from `localhost` and `127.0.0.1`.
- **Accept-Encoding normalisation** — normalises to `gzip` or `deflate` for text; unsets for binary assets. A deflate response is its own cache object: Varnish transcodes gzip, not deflate, so that object is not served to a gzip or identity client.
- **Cookie stripping** — removes cookies for static assets to improve cache hit rates.
- **Cache TTLs** — 1 day TTL with 7 day grace for static assets; 1 hour grace for other content.
- **5xx error handling** — abandons failed background refreshes so the good cached page remains available within its existing grace window. Without a usable stale page, origin errors reach the client but are not cached; errors do not extend grace.
- **X-Cache header** — adds `HIT`/`MISS` for cache observability.

The backend address differs between modes through the adapter: Docker Compose uses `web:80`; standalone defaults to `127.0.0.1:8080`. `render-vcl` generates backend VCL from `VARNISH_BACKEND_HOST`, `VARNISH_BACKEND_PORT`, and `VARNISH_BACKEND_PROBE_PATH`.

## Docker Compose Example

The repo includes a `docker-compose.yml` sample:

- `varnish` service on port 80, using `VARNISH_BACKEND_*` to target the backend.
- `web` backend running `nginx:alpine`.

```bash
docker compose up
```

## SSL

Varnish doesn't understand HTTPS natively, so requests need rerouting:

```
HTTPS → Nginx:443 → Varnish:80 → Nginx:80 (internal) → Website
HTTP  → Varnish:80 → Nginx:80 (internal) → Website
```

The TLS proxy must overwrite client-supplied `X-Forwarded-Host` and `X-Forwarded-Proto` values rather than append to them. Varnish preserves the values for origin semantics and isolates their exact combinations in the cache key; direct requests, including requests that bypass the proxy, therefore cannot reuse a proxy variant. Varnish uses `X-Forwarded-Proto` to resolve the default port in scheme-relative invalidation references; direct HTTP requests use HTTP when the header is absent.

With Docker networking this is straightforward to set up and performs well.

## Image Updates

The Docker CI workflow runs every Monday at 03:17 UTC. Each run pulls the
floating `debian:trixie-slim` base and upgrades its packages before building,
scanning, testing, and publishing the image. The scan must remain free of
fixable HIGH/CRITICAL vulnerabilities before Docker Hub publication proceeds.

## Development

### Run cache checks in a sandbox

From the repository root, build the development image with Docker and internet access.
The image includes the source and the same Varnish package as the release image.

```bash
docker build -f dev.Dockerfile -t varnish-dev .
docker run --rm --network none varnish-dev
```

The default command, `make test-dev`, compiles the VCL and runs Varnish and a
Python origin on loopback. It checks cache hits, cookies, and invalidation.
It needs no Docker socket, published ports, or other checkout.

To test local edits without a rebuild, mount the checkout read-only.

```bash
docker run --rm --network none -v "$PWD:/workspace:ro" varnish-dev
```

For an interactive shell, run the following command. Run `make test-dev` in
`/workspace` after each edit. Rebuild if you change `install.sh` or `dev.Dockerfile`.

```bash
docker run --rm -it -v "$PWD:/workspace:ro" varnish-dev bash
```

### Run the full Docker tests

Run these commands on a host with Docker, Compose, Bash, Make, Python 3, curl, and OpenSSL.
The full suite builds images, mounts files, and publishes ports on loopback.

```bash
make test              # default build, smoke, integration, and cache checks
make test-e2e-hard     # stronger hostile-backend proofs
```

The tests share image tags and host ports. Run one target at a time, for example `make test-vcl-compile`.

Before handoff, run the complete Docker gates serially:

```bash
COMPOSE_PARALLEL_LIMIT=1 make -j1 test test-e2e-hard
```

Wait for this command to return before you start another Docker test or campaign. The test recipes use teardown traps to remove containers and Compose resources. Do not interrupt or overlap that teardown.

For the safe full-gate method, use the disposable-tag runner:

```bash
make test-safe
# equivalent to: bash ./scripts/run-docker-gates.sh
```

It builds a disposable `varnish-176-gates-$$:test` image, runs the same serial gates with that tag for both `IMAGE` and Compose `VARNISH_IMAGE`, and removes the image on exit. Every test container is capped (`--cpus`/`--memory`/`--pids-limit`; daemon Varnish `1 CPU / 2g / 512`, short-lived checks `512m / 100`) and every published test port binds to `127.0.0.1`. Compose services carry the same limits and loopback-only ports. The runner tees output to `${TMPDIR:-/tmp}/varnish-176-gates-$$.log` so failure diagnostics are preserved.

### Exploratory testing

See the exploratory reports for [runtime preflight and HTTP cache](docs/exploratory-testing/2026-10-31-runtime-cache.md) and [language variants and mutation invalidation](docs/exploratory-testing/2026-11-08-http-cache.md).

### Campaign origin observations

`make test-campaign-origin-observation` checks the campaign backend observation API
against real origin sockets and Varnish. In `test/campaign/backend.py`:

- `get_request(request_id)` looks up an integer or wire-string origin ID in O(1),
  raising `KeyError` for unknown IDs. No-argument calls retain the server's socket
  accept hook.
- `request_for_response(response)` correlates a campaign HTTP response with its
  origin record. Cache HITs and synthetic responses return `None`: a cached
  `X-Backend-Request-Id` does not represent a new origin interaction.
- `checkpoint()` marks an observation window. `requests_since(checkpoint)` returns
  its records; `request_for_response(response, since=checkpoint)` excludes older
  interactions. Checkpoints belong to one server and remain valid across resets.

Property checks inspect correlated records, not path-filtered global history or
JSON echo bodies. Header probes purge their URLs before observing origin headers.

### Hostile Backend Fixture Contract

The `nginx:alpine` compose backend covers the happy-path smoke tests. A separate hostile backend fixture exists only to prove behaviours nginx can't expose clearly enough for E2E assertions.

**Endpoints required:**

| Endpoint | Purpose |
|---|---|
| `GET /static/app.css` | Cacheable static asset; must echo whether a `Cookie` reached origin |
| `GET /account` | Dynamic pass-through; must echo caller identity from `Cookie` |
| `GET /set-cookie` | Must return `Set-Cookie`; must not be shared across clients |
| `GET /forwarded-host` | Must reflect `X-Forwarded-Host` (or the request `Host`) in a cacheable response |
| `GET /forwarded-proto` | Must use `X-Forwarded-Proto` to choose a cacheable redirect or normal response |
| `GET /encoding-article` | Honours `Accept-Encoding` with gzip, zlib-wrapped deflate, or plain text, and sends `Vary: Accept-Encoding` |
| `GET /location-target`, `GET /content-location-target` | Cacheable targets referenced by unsafe-method responses (RFC 9111 §4.4) |
| POST `/dir/mutate?header=Location&ref=item` (also `Content-Location`, relative, slash-relative and absolute dot-segment, query and fragment variants; optional repeated `extra_header`/`extra_value` pairs add response headers) | Must invalidate the resolved cacheable `/dir/item` or `/item` target; ordinary path resolution must preserve unrelated objects |
| unsafe `/create-rel`, `/create-abs`, `/create-abs-default-port`, `/create-abs-empty-port`, `/create-https-default-port`, `/create-abs-mixed-host`, `/create-abs-upper-host`, `/create-cross-host`, `/create-cross-host-mixed`, `/create-content-location`, `/create-content-location-abs-mixed`, `/create-content-location-abs-upper-host` | Must return `Location`/`Content-Location` referencing the targets above, including default-port variants, mixed-case and uppercase same-host, and cross-host forms |

**Every response must include:**
- `X-Backend: hostile` — proves the backend handled the request.
- `X-Backend-Request-Id` — unique per origin hit, used to detect cache reuse.

**Response contract:**

- `/static/app.css` — body contains `asset=app.css` and `cookie=none` when no cookie reached origin. Should be cacheable; tests expect `X-Cache: MISS` then `X-Cache: HIT`.
- `/account` — body contains `route=account` and `client=<name>` from the cookie. Must not carry `Set-Cookie`. Both requests should produce `X-Cache: MISS` with different request ids.
- `/set-cookie` — body contains `route=set-cookie` and `client=<name>`. Must include `Set-Cookie: session=<name>; Path=/`. Every request should produce `X-Cache: MISS` with different request ids across clients.

**Proof matrix:**

1. Static asset with `Cookie` strips the cookie before origin on safe GET/HEAD requests — assert `cookie=none`, `X-Cache: MISS` then `HIT`. Mutating requests (`POST`, `PUT`, `DELETE`, `PATCH`) preserve `Cookie` headers and pass directly to origin.
2. Non-static request with `Cookie` is passed per-client — assert separate `X-Backend-Request-Id` values; bob must not see alice's response.
3. Dynamic URL whose query value ends in a static extension (e.g. `?q=jquery.js`) is not treated as a static asset — cookies reach origin per-client with separate request ids, while a real static asset with a query string (`/static/app.css?v=2`) still strips cookies and caches.
4. Response with `Set-Cookie` is never shared from cache — assert separate request ids and `Set-Cookie` values per client.
5. Requests with hostile `X-Forwarded-Host` or `X-Forwarded-Proto` variants cache separate origin responses and cannot populate the victim's normal or trusted-proxy variant.
6. A successful unsafe request whose response carries `Location` or `Content-Location` (RFC 9111 §4.4) invalidates the cached object for the referenced URI on the same host (relative or absolute reference), while a cross-host reference must not invalidate same-host cache entries. Relative paths resolve against the unsafe request's directory. Every resolved path (relative, slash-relative such as `/a/../item`, or absolute such as `http://host/a/../item`) has its literal dot segments removed (RFC 3986 §5.2.4), preserves the query verbatim, and discards the fragment. VCL bounds dot-segment reduction to eight passes; unusually deep same-host references still requiring reduction conservatively invalidate the same host's cache instead of leaving stale data, while deep cross-host references invalidate nothing. Scheme-relative (`//host/path`) references inherit the request scheme (using `X-Forwarded-Proto` behind a TLS proxy) and follow the same resolution rules.

Out of scope: additional routes, extra Cache-Control permutations, replacing the nginx smoke backend.

---

(c) 2017 Jonathan Baldie
