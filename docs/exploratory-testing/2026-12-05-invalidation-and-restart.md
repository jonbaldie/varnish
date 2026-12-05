# Exploratory testing: invalidation, grace, and restart (2026-12-05)

Two product bugs were confirmed and filed: [#189](https://github.com/jonbaldie/varnish/issues/189) and [#190](https://github.com/jonbaldie/varnish/issues/190). The [transcript](2026-12-05-invalidation-and-restart/transcript.txt) records the decisive responses. The origin was a controllable HTTP server, not a production application. Client values were synthetic.

## Starting state

- Tested commit `119a668150d4a31566f89e85e9c2914aef2de774` (`master`). The image was built from `git archive` of that commit, not from the dirty working tree. `Dockerfile`, `install.sh`, and `lockfile-pins.txt` were dirty and were left untouched. Those files are not what this pass ran.
- Docker 29.8.2 on OrbStack, arm64. The image identified itself as Varnish 7.7.0, revision `71fc9d211c471106e4be590f3816a56ba156a833`.
- Isolated Docker network, loopback-published ports, `malloc,64m`. The origin echoed the request and numbered its responses. Host `app.test` was used unless a journey says otherwise.
- Open and closed issues were searched before filing. Related closed reports include [#111](https://github.com/jonbaldie/varnish/issues/111) (spaces in a reference), [#70](https://github.com/jonbaldie/varnish/issues/70) (PURGE ACL, rejected), [#161](https://github.com/jonbaldie/varnish/issues/161) (5xx replacing grace), and [#2](https://github.com/jonbaldie/varnish/issues/2) (restarting the distro service inside the container). None of those is the comma-space skip or the Compose environment claim.

Early driver files were written outside the scratch directory (`/tmp/et-scratch-path.txt`, `/tmp/et-body.txt`, `/tmp/et-body2.txt`). They were removed. The article miss/hit and static cookie-strip checks were rerun inside scratch. Those rerun responses are in the transcript. Conclusions below use the scratch evidence, not the removed files.

## Journeys

### Browse a cacheable page

Ordinary path: `GET /static/app.css?v=rerun` with `Cookie: session=alice` missed, and the origin recorded `cookie=none`. A second request with `Cookie: session=bob` hit the same origin response. `GET /article-rerun` missed, then hit.

Variations that matched the documented cache behavior:

- `/account` with two different cookies missed twice and echoed each cookie. `/profile` with two different `Authorization` values missed twice. An anonymous `/profile` was not a hit of an authorized response.
- A conditional `GET` with `If-None-Match` was a 304. The origin saw no `If-None-Match` and returned 200; Varnish stored that object and answered 304 to the client. A later unconditional GET hit the full body. Reload and `If-Modified-Since` behaved the same way.
- `HEAD` returned 200 with `Content-Length` and no message body. The following `GET` was a hit of the full body. An earlier `curl -X HEAD` failure was curl trying to read a body that a HEAD response does not include.
- `Range: bytes=0-4` returned 206 of 5 bytes. The following full GET was a 200 hit of 163 bytes.
- Gzip and deflate were separate objects. An identity client received a gunzipped hit of the gzip object, with a weak ETag. `Accept-Encoding: identity;q=0` returned 406 twice ([#183](https://github.com/jonbaldie/varnish/issues/183) stays fixed). A quoted `Surrogate-Control` max-age on a `Cache-Control: private, no-store` response was not cached ([#187](https://github.com/jonbaldie/varnish/issues/187) stays fixed).
- `Host: bad host` returned 400.

### Keep a page up while the origin fails

`/news` was cached with `max-age=1`. After the origin was switched to HTTP 500, five requests over the next several seconds stayed `200`, `X-Cache: HIT`, body `news-body=v1`, with `Age` climbing from 3. When the origin returned a new 200, the following request hit `news-body=v2`. A page that had never been cached returned 500 twice, with two origin ids, so the error was not stored.

Stopping the origin after `/outage` was stale still served `outage-v1` (`Age: 13`). A `must-revalidate` object, after its TTL, returned `503 Backend fetch failed` once the origin was stopped, not the stale body. A URL that had never been cached also returned 503. That matches the grace comment: `must-revalidate` sets grace to 0 and an unreachable origin is 503.

A stale object whose origin then returned 404 with `max-age=60` was replaced by that 404 on the next request. The origin explicitly allowed the 404 to be cached. That was not filed.

### Publish an update, then change the backend

Successful unsafe responses invalidated ordinary references. Relative `Location: item` from `/dir/mutate` invalidated `/dir/item` and left `/dir/other` as a hit. Scheme-relative `//app.test/...` invalidated the target. `//other.test/...` did not. `sub/../item-dot`, `http://app.test:80/...`, a fragment, and a query string each invalidated only the resolved URL. A sibling query stayed a hit.

A reference whose only special character was a space (`Location: /replay-space?q=hello world`) invalidated the cached URL. [#111](https://github.com/jonbaldie/varnish/issues/111) stays fixed. A comma with no following space also invalidated.

A single `Location` or `Content-Location` containing comma-space did not. Filed as [#189](https://github.com/jonbaldie/varnish/issues/189). After a Varnish restart, on URLs that had not been requested before:

1. `GET /replay-a?q=New%20York,%20NY` missed (`X-Origin-N: 64`), then hit.
2. `POST` returned 201 with `Location: /replay-a?q=New York, NY`.
3. The next GET was still `X-Cache: HIT` of origin 64.

The same miss happened for `PUT` with `Content-Location: http://app.test/replay-b?q=foo, bar`, for `DELETE` with `Location: /files/New York, NY`, and for a second query-form `Location` (`/replay-e?q=New York, NY`, still origin 94). Controls on that same cache: posting to the cached URL itself invalidated it; a `Location` that was already percent-encoded (`New%20York,%20NY`, no literal comma-space) invalidated it. The `, ` guard in `cache-policy.vcl` skips the reference before the ban is built. The VCL comment describes multi-valued fields. These responses had one field value.

Loopback `PURGE` returned 200 and the next gzip and deflate requests missed. A PURGE from the host returned 405. [#70](https://github.com/jonbaldie/varnish/issues/70) was not reopened. An identity GET after that purge was a gunzipped hit of the gzip object fetched on the post-purge miss, not a variant the purge had missed.

A one-shot `/start.sh --check` with a resolvable backend exited 0. The same check with `VARNISH_STORAGE=notastorage,1m` exited 1 and named the unknown storage method. The already running service kept answering. A `VARNISH_START` override combined with the image's other settings was rejected. Running `--check` inside the container that was already listening failed with `Could not get socket 0.0.0.0:80: Address already in use` before it could show whether a candidate would be published. This pass did not compare a persisted `backend.vcl` before and after a successful check in that same container.

The README says a restart applies changed backend environment values. Filed as [#190](https://github.com/jonbaldie/varnish/issues/190). An isolated Compose project started with `VARNISH_BACKEND_HOST=web1`. `GET /switch-a` returned `who=web1`. The Compose file was changed to `web2` and `docker compose restart varnish` succeeded. After Varnish answered again, `printenv VARNISH_BACKEND_HOST` was still `web1`, and `GET /after-restart-2` was a miss that returned `who=web1`. `docker compose up -d` recreated the container and `GET /after-up` returned `who=web2`. That recreate was recorded before the later `web1` / `after-restart-2` replay, so the transcript timestamps are not in journey order. The same restart did reload a mounted policy: after `X-Et-Mark` was added to `vcl_deliver`, the next response included `X-Et-Mark: edited`. Empty replies in the first second after restart were the process coming back, not a separate defect.

## Not filed

A client can set `X-Forwarded-Proto: https` with `Host: app.test:443` and the response is then a hit for `Host: app.test` with no forwarded-proto header. The stored body was generated with `xfp=https` (origin 108 for both). The README says Varnish does not sanitize that header and that the TLS proxy must overwrite it. The collision matches that documented trust boundary, so it was not filed. It matters for the direct HTTP quick start, where no proxy overwrites the header.

## Blocked or not explored

TLS, a browser, and a production origin were not used. `Vary: Accept-Language` was not repeated; the 2026-11-08 pass already covered it. Backend-file bytes before and after `--check` in one long-lived container were not compared, because `--check` could not bind the listen port while `varnishd` was running. The local `COMPOSE_PARALLEL_LIMIT=1 make -j1 test test-e2e-hard` gate was not run. It builds shared image tags and uses fixed ports, and this checkout has unrelated Dockerfile and install-script edits that the gate would build. This pass tested the committed tree through `git archive`.
