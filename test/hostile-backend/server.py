#!/usr/bin/env python3
"""Hostile backend test fixture for Varnish E2E testing.

This HTTP server implements the hostile backend contract documented in README.md.
It exposes behaviors that prove Varnish correctly handles cookie stripping and
cache isolation in ways that a standard nginx backend cannot demonstrate clearly.

The fixture provides three critical test endpoints:
- /static/app.css: Proves cookies are stripped from cacheable static assets
- /account: Proves cookie-bearing dynamic requests are passed, not cached
- /set-cookie: Proves responses with Set-Cookie are isolated per client
- /forwarded-host and /forwarded-proto: Proves forwarding-header cache isolation
- /echo-headers: Proves request header normalization at the origin

Every response includes X-Backend-Request-Id to prove cache hits vs origin hits.
"""

import email.utils
import gzip
import os
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from itertools import count
from urllib.parse import parse_qs, urlsplit


REQUEST_IDS = count(1)


def parse_client_identity(cookie_header: str | None) -> str:
    """Extract client identity from Cookie header for test scenario tracking.
    
    Parses the test cookie 'client=<identity>' to enable E2E tests to prove
    that different clients receive isolated responses and that Varnish does
    not leak cached responses across client boundaries.
    
    Args:
        cookie_header: Raw Cookie header value, may be None
        
    Returns:
        Client identity string (e.g., "alice", "bob") or "anonymous"
    """
    if not cookie_header:
        return "anonymous"

    for part in cookie_header.split(";"):
        name, sep, value = part.strip().partition("=")
        if sep and name == "client":
            return value or "anonymous"

    return "anonymous"


def parse_auth_identity(auth_header: str | None) -> str:
    """Extract client identity from Authorization header for test scenario tracking.

    Parses Bearer, Basic, or custom tokens to enable E2E tests to prove
    that authenticated responses are never cached or leaked across clients.

    Args:
        auth_header: Raw Authorization header value, may be None

    Returns:
        Client identity string or "anonymous"
    """
    if not auth_header:
        return "anonymous"

    parts = auth_header.strip().split()
    if len(parts) >= 2:
        return parts[1]

    return auth_header.strip()


def mixed_case_host(host: str) -> str:
    hostname, sep, port = host.partition(":")
    if hostname.lower() == "localhost":
        hostname = "LocalHost"
    elif hostname:
        hostname = hostname[0].upper() + hostname[1:]
    return hostname + sep + port


class Handler(BaseHTTPRequestHandler):
    """HTTP request handler implementing the hostile backend test contract.
    
    Provides three test endpoints that prove Varnish cookie handling and cache
    isolation semantics. Each response includes X-Backend-Request-Id to enable
    tests to distinguish cache hits from origin hits.
    """
    server_version = "hostile-backend/1.0"

    def do_GET(self) -> None:
        cookie_header = self.headers.get("Cookie")
        clean_path = self.path.split("?")[0].lower()

        # Health check endpoints for container readiness probes.
        # "/" is used by the main VCL backend probe; "/ready" by the hostile
        # compose healthcheck. Both must return 200 so Varnish marks the
        # backend as healthy before any test assertions run.
        if clean_path in ("/", "/ready"):
            self.respond(200, "ready=ok\n")
            return

        if clean_path == "/echo-headers":
            accept_encoding = self.headers.get("Accept-Encoding") or "none"
            self.respond(200, f"accept_encoding={accept_encoding}\n")
            return

        if clean_path == "/forwarded-host":
            forwarded_host = self.headers.get("X-Forwarded-Host")
            effective_host = forwarded_host or self.headers.get("Host") or "missing"
            self.respond(
                200,
                f"forwarded_host={effective_host}\n",
                extra_headers={"Cache-Control": "public, max-age=600"},
            )
            return

        if clean_path == "/forwarded-proto":
            forwarded_proto = self.headers.get("X-Forwarded-Proto") or "none"
            if forwarded_proto.lower() != "https":
                self.respond(
                    301,
                    f"forwarded_proto={forwarded_proto}\n",
                    extra_headers={
                        "Cache-Control": "public, max-age=600",
                        "Location": f"https://{self.headers.get('Host') or 'missing'}"
                        f"{self.path}",
                    },
                )
            else:
                self.respond(
                    200,
                    f"forwarded_proto={forwarded_proto}\n",
                    extra_headers={"Cache-Control": "public, max-age=600"},
                )
            return

        # Text response that honours Accept-Encoding. Varnish must not reuse
        # the deflate body for a client that did not accept deflate.
        if clean_path == "/encoding-article":
            self.respond_negotiated_encoding(b"article-plain-text")
            return

        if clean_path == "/error":
            body = "route=error\n"
            self.respond(500, body)
            return

        if clean_path == "/short-cache":
            body = "route=short-cache\n"
            self.respond(
                200,
                body,
                extra_headers={"Cache-Control": "public, max-age=10"},
            )
            return

        # Cacheable targets referenced by Location/Content-Location headers
        # returned from unsafe-method endpoints (RFC 9111 §4.4).
        if clean_path == "/dir/mutate" and self.command == "POST":
            params = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
            header = params.get("header", ["Location"])[0]
            reference = params.get("ref", ["item"])[0]
            extra_headers = {header: reference}
            # Optional paired extra headers let tests forge cache-policy working fields.
            for name, value in zip(params.get("extra_header", []), params.get("extra_value", [])):
                extra_headers[name] = value
            self.respond(201, "mutated\n", extra_headers=extra_headers)
            return

        if clean_path in ("/dir/item", "/item", "/dir/", "/dir/a/"):
            self.respond(
                200, "relative-target\n", extra_headers={"Cache-Control": "max-age=300"}
            )
            return

        if clean_path == "/location-target":
            body = "route=location-target\n"
            self.respond(
                200,
                body,
                extra_headers={"Cache-Control": "public, max-age=3600"},
            )
            return

        if clean_path == "/content-location-target" or clean_path.startswith(
            "/content-location-target/"
        ):
            body = "route=content-location-target\n"
            self.respond(
                200,
                body,
                extra_headers={"Cache-Control": "public, max-age=3600"},
            )
            return

        # Stale revalidation endpoints (RFC 9111 §5.2.2.2, §5.2.2.8, §5.2.2.10).
        # Responses carrying must-revalidate or proxy-revalidate (or s-maxage,
        # which implies proxy-revalidate) must not be served stale from grace.
        revalidate_routes = {
            "/revalidate/must-revalidate": "public, max-age=1, must-revalidate",
            "/revalidate/proxy-revalidate": "public, max-age=1, proxy-revalidate",
            "/revalidate/s-maxage": "public, s-maxage=1",
            "/revalidate/casing-must-revalidate": "public, max-age=1, MUST-REVALIDATE",
            "/revalidate/s-maxage-space": "public, s-maxage = 1",
            "/revalidate/normal-grace": "public, max-age=1",
        }
        if clean_path in revalidate_routes:
            route_name = clean_path.rsplit("/", 1)[-1]
            body = f"route={route_name}\n"
            self.respond(
                200,
                body,
                extra_headers={"Cache-Control": revalidate_routes[clean_path]},
            )
            return

        revalidate_static = {
            "/static/must-revalidate.css": "public, max-age=1, must-revalidate",
            "/static/proxy-revalidate.css": "public, max-age=1, proxy-revalidate",
            "/static/s-maxage.css": "public, s-maxage=1",
            "/static/normal-grace.css": "public, max-age=1",
        }
        if clean_path in revalidate_static:
            asset = clean_path.rsplit("/", 1)[-1]
            body = f"asset={asset}\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": revalidate_static[clean_path]},
            )
            return

        # Unsafe-method endpoints that reference a second URI via the
        # Location or Content-Location response header (RFC 9111 §4.4).
        # The query string is echoed into the referenced URI so each test
        # run exercises cache objects unique to that run.
        if clean_path in (
            "/create-rel",
            "/create-space-location",
            "/create-tab-location",
            "/create-content-location-tab",
            "/create-abs-space-location",
            "/create-content-location-space",
            "/create-abs",
            "/create-abs-query",
            "/create-authority-only",
            "/create-abs-default-port",
            "/create-abs-empty-port",
            "/create-https-default-port",
            "/create-abs-mixed-host",
            "/create-abs-upper-host",
            "/create-cross-host",
            "/create-cross-host-mixed",
            "/create-content-location",
            "/create-content-location-abs-query",
            "/create-content-location-abs-mixed",
            "/create-content-location-abs-upper-host",
            "/create-comma-space-location",
            "/create-abs-comma-space-location",
            "/create-comma-space-content-location",
            "/create-abs-comma-space-content-location",
            "/create-comma-space-location-path",
            "/create-cross-host-comma-space",
            "/create-comma-location",
            "/create-encoded-comma-space-location",
            "/create-two-location",
            "/create-comma-slash-location",
            "/create-comma-scheme-location",
            "/create-comma-slash-content-location",
            "/create-comma-scheme-content-location",
        ):
            if self.command in ("POST", "PUT", "DELETE", "PATCH", "MKCOL"):
                query = self.path.split("?", 1)[1] if "?" in self.path else ""
                suffix = f"?{query}" if query else ""
                host = self.headers.get("Host") or "localhost"
                if clean_path == "/create-rel":
                    extra = {"Location": f"/location-target{suffix}"}
                    self.respond(201, "route=create-rel\n", extra_headers=extra)
                elif clean_path == "/create-space-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?search=hello world&case={case}"
                    }
                    self.respond(
                        201, "route=create-space-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-tab-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?tab=1\t2&case={case}"
                    }
                    self.respond(201, "route=create-tab-location\n", extra_headers=extra)
                elif clean_path == "/create-content-location-tab":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": f"/content-location-target/{case}\tdata"
                    }
                    self.respond(
                        200,
                        "route=create-content-location-tab\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-abs-space-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": (
                            f"http://{host}/location-target?search=hello world&case={case}"
                        )
                    }
                    self.respond(
                        201,
                        "route=create-abs-space-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-content-location-space":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": f"/content-location-target/{case} Doc 1"
                    }
                    self.respond(
                        200,
                        "route=create-content-location-space\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-abs":
                    extra = {"Location": f"http://{host}/location-target{suffix}"}
                    self.respond(201, "route=create-abs\n", extra_headers=extra)
                elif clean_path == "/create-abs-query":
                    extra = {"Location": f"http://{host}{suffix}"}
                    self.respond(201, "route=create-abs-query\n", extra_headers=extra)
                elif clean_path == "/create-authority-only":
                    extra = {"Location": f"http://{host}"}
                    self.respond(
                        201, "route=create-authority-only\n", extra_headers=extra
                    )
                elif clean_path == "/create-abs-default-port":
                    extra = {
                        "Location": f"http://localhost:080/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-abs-default-port\n", extra_headers=extra
                    )
                elif clean_path == "/create-abs-empty-port":
                    extra = {
                        "Location": f"http://localhost:/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-abs-empty-port\n", extra_headers=extra
                    )
                elif clean_path == "/create-https-default-port":
                    extra = {
                        "Location": f"https://localhost:0443/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-https-default-port\n", extra_headers=extra
                    )
                elif clean_path == "/create-abs-mixed-host":
                    extra = {
                        "Location": f"http://{mixed_case_host(host)}/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-abs-mixed-host\n", extra_headers=extra
                    )
                elif clean_path == "/create-abs-upper-host":
                    extra = {
                        "Location": f"http://{host.upper()}/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-abs-upper-host\n", extra_headers=extra
                    )
                elif clean_path == "/create-cross-host":
                    extra = {
                        "Location": f"http://other.example.test:9999/location-target{suffix}"
                    }
                    self.respond(201, "route=create-cross-host\n", extra_headers=extra)
                elif clean_path == "/create-cross-host-mixed":
                    extra = {
                        "Location": f"http://Other.Example.Test:9999/location-target{suffix}"
                    }
                    self.respond(
                        201, "route=create-cross-host-mixed\n", extra_headers=extra
                    )
                elif clean_path == "/create-content-location-abs-mixed":
                    extra = {
                        "Content-Location": (
                            f"http://{mixed_case_host(host)}/content-location-target{suffix}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-content-location-abs-mixed\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-content-location-abs-query":
                    extra = {"Content-Location": f"http://{host}{suffix}"}
                    self.respond(
                        200,
                        "route=create-content-location-abs-query\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-comma-space-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?q=New York, NY&case={case}"
                    }
                    self.respond(
                        201, "route=create-comma-space-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-abs-comma-space-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": (
                            f"http://{host}/location-target?q=New York, NY&case={case}"
                        )
                    }
                    self.respond(
                        201,
                        "route=create-abs-comma-space-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-comma-space-content-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": (
                            f"/content-location-target?q=foo, bar&case={case}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-comma-space-content-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-abs-comma-space-content-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": (
                            f"http://{host}/content-location-target?q=foo, bar&case={case}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-abs-comma-space-content-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-comma-space-location-path":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/content-location-target/{case} New York, NY"
                    }
                    self.respond(
                        201,
                        "route=create-comma-space-location-path\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-cross-host-comma-space":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": (
                            "http://other.example.test:9999/location-target"
                            f"?q=New York, NY&case={case}"
                        )
                    }
                    self.respond(
                        201, "route=create-cross-host-comma-space\n", extra_headers=extra
                    )
                elif clean_path == "/create-comma-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?q=foo,bar&case={case}"
                    }
                    self.respond(
                        201, "route=create-comma-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-encoded-comma-space-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?q=New%20York,%20NY&case={case}"
                    }
                    self.respond(
                        201,
                        "route=create-encoded-comma-space-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-comma-slash-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": f"/location-target?q=a, /b&case={case}"
                    }
                    self.respond(
                        201, "route=create-comma-slash-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-comma-scheme-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": (
                            f"http://{host}/location-target?q=a, "
                            f"http://example.com/x&case={case}"
                        )
                    }
                    self.respond(
                        201, "route=create-comma-scheme-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-comma-slash-content-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": (
                            f"/content-location-target?q=a, /b&case={case}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-comma-slash-content-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-comma-scheme-content-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Content-Location": (
                            f"http://{host}/content-location-target?q=a, "
                            f"http://example.com/x&case={case}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-comma-scheme-content-location\n",
                        extra_headers=extra,
                    )
                elif clean_path == "/create-two-location":
                    case = query.removeprefix("case=")
                    extra = {
                        "Location": [
                            f"/location-target?case={case}-one",
                            f"/location-target?case={case}-two",
                        ]
                    }
                    self.respond(
                        201, "route=create-two-location\n", extra_headers=extra
                    )
                elif clean_path == "/create-content-location-abs-upper-host":
                    extra = {
                        "Content-Location": (
                            f"http://{host.upper()}/content-location-target{suffix}"
                        )
                    }
                    self.respond(
                        200,
                        "route=create-content-location-abs-upper-host\n",
                        extra_headers=extra,
                    )
                else:
                    extra = {
                        "Content-Location": f"/content-location-target{suffix}"
                    }
                    self.respond(
                        200, "route=create-content-location\n", extra_headers=extra
                    )
            else:
                self.respond(
                    200,
                    f"route={clean_path.lstrip('/')}\n",
                    extra_headers={"Cache-Control": "public, max-age=60"},
                )
            return

        if clean_path in ("/mutation-error-4xx", "/mutation-error-5xx"):
            if self.command in ("POST", "PUT", "DELETE", "PATCH", "MKCOL"):
                status = 409 if clean_path.endswith("4xx") else 500
                self.respond(status, f"route={clean_path.lstrip('/')}\n")
            else:
                self.respond(
                    200,
                    f"route={clean_path.lstrip('/')}\n",
                    extra_headers={"Cache-Control": "public, max-age=60"},
                )
            return

        # Non-static pages whose origin sends an invalid or Unix Epoch Expires
        # value. RFC 9111 §5.3 treats both as already expired. Varnish's
        # RFC2616_Ttl treats values parsing to 0 as absent and falls back to
        # default_ttl, so the shared cache policy must recognise them too.
        expired_expires_pages = {
            "/page/expires-zero": "0",
            "/page/expires-minus-one": "-1",
            "/page/expires-invalid": "not-a-date",
            "/page/expires-epoch": "Thu, 01 Jan 1970 00:00:00 GMT",
            # Shape-matching but invalid HTTP-dates. RFC 9111 §5.3 treats
            # these as already expired; a structural regex is not enough.
            "/page/expires-bad-month": "Thu, 01 Foo 2026 00:00:00 GMT",
            "/page/expires-bad-day": "Thu, 99 Jan 2026 00:00:00 GMT",
            "/page/expires-bad-time": "Thu, 01 Jan 2026 99:99:99 GMT",
            "/page/expires-bad-dow": "Xyz, 01 Jan 2026 00:00:00 GMT",
            # 1 Jan 2026 was a Thursday, so Sunday is a mismatched day-of-week.
            "/page/expires-dow-mismatch": "Sun, 01 Jan 2026 00:00:00 GMT",
        }
        if clean_path in expired_expires_pages:
            page = clean_path.rsplit("/", 1)[-1]
            body = f"page={page}\n"
            self.respond(
                200,
                body,
                content_type="text/html; charset=utf-8",
                extra_headers={"Expires": expired_expires_pages[clean_path]},
            )
            return

        # Control: the acceptance date is a real future IMF-fixdate (1 Jan
        # 2027 was a Friday) and must still be cached.
        if clean_path == "/page/expires-future-imf":
            body = "page=expires-future-imf\n"
            self.respond(
                200,
                body,
                content_type="text/html; charset=utf-8",
                extra_headers={"Expires": "Fri, 01 Jan 2027 00:00:00 GMT"},
            )
            return

        # Control: Cache-Control max-age overrides a shape-matching invalid
        # Expires (RFC 9111 §5.3).
        if clean_path == "/page/maxage-over-bad-expires":
            body = "page=maxage-over-bad-expires\n"
            self.respond(
                200,
                body,
                content_type="text/html; charset=utf-8",
                extra_headers={
                    "Cache-Control": "public, max-age=3600",
                    "Expires": "Thu, 01 Foo 2026 00:00:00 GMT",
                },
            )
            return

        # Control: a non-static page with a valid future Expires is genuinely
        # fresh and must still be cached.
        if clean_path == "/page/future-expires":
            body = "page=future-expires\n"
            self.respond(
                200,
                body,
                content_type="text/html; charset=utf-8",
                extra_headers={
                    "Expires": email.utils.formatdate(
                        time.time() + 86400, usegmt=True
                    ),
                },
            )
            return

        # Control: Cache-Control max-age overrides Expires entirely
        # (RFC 9111 §5.3), so an invalid Expires beside it is ignored.
        if clean_path == "/page/maxage-over-invalid-expires":
            body = "page=maxage-over-invalid-expires\n"
            self.respond(
                200,
                body,
                content_type="text/html; charset=utf-8",
                extra_headers={
                    "Cache-Control": "public, max-age=600",
                    "Expires": "0",
                },
            )
            return

        # Zero-freshness static assets: the origin allows storage (no
        # no-store/no-cache/private) but grants zero freshness. Builtin
        # Varnish treats beresp.ttl <= 0s as hit-for-miss; the shared cache
        # policy must not overwrite that with a static-extension TTL.
        if clean_path == "/static/zero-maxage.css":
            body = "asset=zero-maxage.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": "max-age=0"},
            )
            return

        if clean_path == "/static/zero-smaxage.css":
            body = "asset=zero-smaxage.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": "s-maxage=0"},
            )
            return

        if clean_path == "/static/past-expires.css":
            body = "asset=past-expires.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={
                    # An hour ago. Never the epoch (00:00:00 UTC 1 Jan 1970):
                    # Varnish's RFC2616_Ttl treats a parsed Expires of 0 as
                    # an absent header and falls back to default_ttl.
                    "Expires": email.utils.formatdate(
                        time.time() - 3600, usegmt=True
                    ),
                },
            )
            return

        # Invalid and Unix Epoch Expires values. RFC 9111 §5.3 treats both as
        # already expired. Varnish's RFC2616_Ttl treats values parsing to 0 as
        # absent and falls back to default_ttl, so the shared policy must
        # recognise each HTTP-date form as well as unparseable values.
        expired_expires = {
            "/static/expires-zero.css": "0",
            "/static/expires-minus-one.css": "-1",
            "/static/expires-invalid.css": "not-a-date",
            "/static/expires-epoch-rfc1123.css": "Thu, 01 Jan 1970 00:00:00 GMT",
            "/static/expires-epoch-rfc850.css": "Thursday, 01-Jan-70 00:00:00 GMT",
            "/static/expires-epoch-asctime.css": "Thu Jan  1 00:00:00 1970",
            "/static/expires-bad-month.css": "Thu, 01 Foo 2026 00:00:00 GMT",
            "/static/expires-bad-day.css": "Thu, 99 Jan 2026 00:00:00 GMT",
            "/static/expires-bad-time.css": "Thu, 01 Jan 2026 99:99:99 GMT",
            "/static/expires-bad-dow.css": "Xyz, 01 Jan 2026 00:00:00 GMT",
            "/static/expires-dow-mismatch.css": "Sun, 01 Jan 2026 00:00:00 GMT",
            "/static/expires-bad-rfc850.css": "Thursday, 99-Jan-26 00:00:00 GMT",
            "/static/expires-bad-asctime.css": "Thu Foo  1 00:00:00 2026",
            "/static/expires-bad-case.css": "fri, 01 jan 2027 00:00:00 gmt",
            "/static/expires-feb31.css": "Tue, 31 Feb 2026 00:00:00 GMT",
        }
        if clean_path in expired_expires:
            asset = clean_path.rsplit("/", 1)[-1]
            body = f"asset={asset}\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Expires": expired_expires[clean_path]},
            )
            return

        # Cache-Control freshness overrides an epoch Expires date (RFC 9111
        # §5.3), for both shared and general cache max-age directives.
        epoch_expires_with_cache_control = {
            "/static/maxage-over-epoch-expires.css": (
                "public, max-age=3600",
                "Thu, 01 Jan 1970 00:00:00 GMT",
            ),
            "/static/smaxage-over-epoch-expires.css": (
                "public, s-maxage=3600",
                "Thu, 01 Jan 1970 00:00:00 GMT",
            ),
        }
        if clean_path in epoch_expires_with_cache_control:
            asset = clean_path.rsplit("/", 1)[-1]
            cache_control, expires = epoch_expires_with_cache_control[clean_path]
            self.respond(
                200,
                f"asset={asset}\n",
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": cache_control, "Expires": expires},
            )
            return

        fresh_http_dates = {
            "/static/expires-future-imf.css": "Fri, 01 Jan 2027 00:00:00 GMT",
            "/static/expires-future-rfc850.css": "Friday, 01-Jan-27 00:00:00 GMT",
            "/static/expires-future-asctime.css": "Fri Jan  1 00:00:00 2027",
        }
        if clean_path in fresh_http_dates:
            asset = clean_path.rsplit("/", 1)[-1]
            self.respond(
                200,
                f"asset={asset}\n",
                content_type="text/css; charset=utf-8",
                extra_headers={"Expires": fresh_http_dates[clean_path]},
            )
            return

        # Control: a valid HTTP-date in the future is real freshness, and a
        # static asset carrying one must still be cached.
        if clean_path == "/static/future-expires.css":
            body = "asset=future-expires.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={
                    "Expires": email.utils.formatdate(
                        time.time() + 86400, usegmt=True
                    ),
                },
            )
            return

        # Control: Cache-Control max-age overrides Expires entirely
        # (RFC 9111 §5.3), so an invalid Expires beside it is ignored.
        if clean_path == "/static/maxage-over-invalid-expires.css":
            body = "asset=maxage-over-invalid-expires.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={
                    "Cache-Control": "public, max-age=600",
                    "Expires": "0",
                },
            )
            return

        # Shape-matching invalid Expires must not override Cache-Control.
        if clean_path == "/static/maxage-over-bad-expires.css":
            body = "asset=maxage-over-bad-expires.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={
                    "Cache-Control": "public, max-age=3600",
                    "Expires": "Thu, 01 Foo 2026 00:00:00 GMT",
                },
            )
            return

        if clean_path == "/static/surrogate-short.css":
            self.respond(
                200,
                "asset=surrogate-short.css\n",
                content_type="text/css; charset=utf-8",
                extra_headers={
                    "Surrogate-Control": "max-age=2",
                    "Cache-Control": "public, max-age=3600",
                },
            )
            return

        if clean_path == "/static/app.css":
            cookie_state = "present" if cookie_header else "none"
            body = f"asset=app.css\ncookie={cookie_state}\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": "public, max-age=86400"},
            )
            return

        if clean_path == "/account":
            client = parse_client_identity(cookie_header)
            body = f"route=account\nclient={client}\n"
            self.respond(200, body)
            return

        if clean_path == "/auth":
            client = parse_auth_identity(self.headers.get("Authorization"))
            body = f"route=auth\nclient={client}\n"
            self.respond(200, body)
            return

        if clean_path == "/set-cookie":
            client = parse_client_identity(cookie_header)
            body = f"route=set-cookie\nclient={client}\n"
            self.respond(
                200,
                body,
                extra_headers={"Set-Cookie": f"session={client}; Path=/"},
            )
            return

        if clean_path == "/private":
            body = "route=private\n"
            self.respond(
                200,
                body,
                extra_headers={"Cache-Control": "private, no-store"},
            )
            return

        # Surrogate-Control used as an ESI capability advertisement: it
        # declares the origin's ESI processing level, it is NOT a storage or
        # freshness grant. The Cache-Control directives must stay in force
        # for the shared cache (W3C Edge Architecture, Surrogate-Control).
        if clean_path == "/private-esi":
            body = "route=private-esi\n"
            self.respond(
                200,
                body,
                extra_headers={
                    "Surrogate-Control": 'content="ESI/1.0"',
                    "Cache-Control": "private, no-store",
                },
            )
            return

        # Short-lived surrogate freshness grants must override both a private
        # Cache-Control policy and a longer downstream max-age.
        if clean_path in (
            "/surrogate-short-private",
            "/surrogate-short-public",
            "/surrogate-short-normalized",
            "/surrogate-short-extended",
        ):
            if clean_path == "/surrogate-short-private":
                cache_control = "private, no-store"
            elif clean_path == "/surrogate-short-extended":
                cache_control = "public, max-age=3600, must-revalidate"
            else:
                cache_control = "public, max-age=3600"
            surrogate_control = {
                "/surrogate-short-normalized": 'content="ESI/1.0"; MAX-AGE = 0002',
                "/surrogate-short-extended": "max-age=2+3",
            }.get(clean_path, "max-age=2")
            self.respond(
                200,
                f"route={clean_path[1:]}\n",
                extra_headers={
                    "Surrogate-Control": surrogate_control,
                    "Cache-Control": cache_control,
                },
            )
            return

        quoted_surrogate_cases = {
            "/surrogate-quoted-positive": ('content="x, max-age=3600"', "private, no-store"),
            "/surrogate-quoted-semicolon": ('content="x; max-age=3600"', "private, no-store"),
            "/surrogate-quoted-space": ('content="x max-age=3600"', "private, no-store"),
            "/surrogate-quoted-escape": (r'content="x\", max-age=3600"', "private, no-store"),
            "/surrogate-quoted-real-zero": ('max-age=0, content="x, max-age=3600"', "public, max-age=3600"),
            "/surrogate-quoted-real-positive": ('max-age=60, content="x, max-age=0"', "private, no-store"),
            "/surrogate-quoted-before-positive": ('content="x, max-age=0", max-age=60', "private, no-store"),
        }
        if clean_path in quoted_surrogate_cases:
            surrogate, cache_control = quoted_surrogate_cases[clean_path]
            self.respond(200, f"route={clean_path}\n", extra_headers={
                "Cache-Control": cache_control,
                "Surrogate-Control": surrogate,
            })
            return

        # Genuine surrogate freshness grant: Surrogate-Control with max-age
        # overrides Cache-Control for the shared cache by design.
        if clean_path == "/surrogate-fresh":
            body = "route=surrogate-fresh\n"
            self.respond(
                200,
                body,
                extra_headers={
                    "Surrogate-Control": "max-age=60",
                    "Cache-Control": "private, no-store",
                },
            )
            return

        # Zero surrogate freshness must override positive downstream freshness
        # in Cache-Control and keep the response out of the shared cache. These
        # variants also cover an omitted Cache-Control header, freshness
        # extensions (+0 and positive stale windows), static assets, leading
        # zeros, and ESI capability tokens on either side of max-age.
        zero_surrogate_headers = {
            "/surrogate-zero-maxage": {
                "Surrogate-Control": "max-age=0",
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-plain": {
                "Surrogate-Control": "max-age=0",
                "Cache-Control": "max-age=3600",
            },
            "/surrogate-zero-maxage-no-cache-control": {
                "Surrogate-Control": "max-age=0",
            },
            "/surrogate-zero-maxage-plus-zero": {
                "Surrogate-Control": "max-age=0+0",
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-plus-window": {
                "Surrogate-Control": "max-age=0+30",
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-plus-window-no-cache-control": {
                "Surrogate-Control": "max-age=0+10",
            },
            "/static/surrogate-zero-window.css": {
                "Surrogate-Control": "max-age=00+30",
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-zero-padded": {
                "Surrogate-Control": "max-age=00",
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-esi-after": {
                "Surrogate-Control": 'content="ESI/1.0", max-age=0',
                "Cache-Control": "public, max-age=3600",
            },
            "/surrogate-zero-maxage-esi-before": {
                "Surrogate-Control": 'max-age=0, content="ESI/1.0"',
                "Cache-Control": "public, max-age=3600",
            },
        }
        if clean_path in zero_surrogate_headers:
            body = f"route={clean_path[1:]}\n"
            self.respond(200, body, extra_headers=zero_surrogate_headers[clean_path])
            return

        # A positive surrogate max-age takes precedence over an invalid Expires,
        # which would otherwise mark the response already expired.
        if clean_path == "/surrogate-fresh-invalid-expires":
            body = "route=surrogate-fresh-invalid-expires\n"
            self.respond(
                200,
                body,
                extra_headers={"Surrogate-Control": "max-age=60", "Expires": "0"},
            )
            return

        # Surrogate-Control no-store: the surrogate itself must not store,
        # even though Cache-Control grants public freshness.
        if clean_path == "/surrogate-nostore":
            body = "route=surrogate-nostore\n"
            self.respond(
                200,
                body,
                extra_headers={
                    "Surrogate-Control": "no-store",
                    "Cache-Control": "public, max-age=60",
                },
            )
            return

        if clean_path == "/vary-star":
            body = "route=vary-star\n"
            self.respond(
                200,
                body,
                extra_headers={"Vary": "*"},
            )
            return

        if clean_path == "/vary-multi-star":
            body = "route=vary-multi-star\n"
            self.respond(
                200,
                body,
                extra_headers={"Vary": "Accept-Encoding, *"},
            )
            return

        if clean_path == "/vary-star-whitespace":
            body = "route=vary-star-whitespace\n"
            self.respond(
                200,
                body,
                extra_headers={"Vary": "  *  "},
            )
            return

        if clean_path == "/vary-normal":
            body = "route=vary-normal\n"
            self.respond(
                200,
                body,
                extra_headers={"Vary": "Accept-Encoding", "Cache-Control": "public, max-age=60"},
            )
            return

        if clean_path == "/vary-custom":
            variant = self.headers.get("X-Variant") or "none"
            body = f"route=vary-custom\nvariant={variant}\n"
            self.respond(
                200,
                body,
                extra_headers={"Vary": "X-Variant", "Cache-Control": "public, max-age=60"},
            )
            return

        if clean_path == "/static/vary-star.css":
            body = "asset=vary-star.css\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Vary": "*", "Cache-Control": "public, max-age=86400"},
            )
            return

        if clean_path == "/static/auth.css":
            client = parse_auth_identity(self.headers.get("Authorization"))
            body = f"asset=auth.css\nclient={client}\n"
            self.respond(
                200,
                body,
                content_type="text/css; charset=utf-8",
                extra_headers={"Cache-Control": "public, max-age=86400"},
            )
            return

        self.respond(404, "route=not-found\n")

    def do_HEAD(self) -> None:
        self.do_GET()

    def do_POST(self) -> None:
        """Handle POST requests identically to GET.

        POST requests must never be served from Varnish's cache.  This handler
        lets the test verify that a POST to a previously-cached URL actually
        reaches the origin (producing a distinct X-Backend-Request-Id) rather
        than being served silently from the GET cache.
        """
        self.do_GET()

    def do_PUT(self) -> None:
        self.do_GET()

    def do_DELETE(self) -> None:
        self.do_GET()

    def do_PATCH(self) -> None:
        self.do_GET()

    def do_MKCOL(self) -> None:
        self.do_GET()

    def do_OPTIONS(self) -> None:
        self.do_GET()

    def do_TRACE(self) -> None:
        self.do_GET()

    def log_message(self, format: str, *args) -> None:
        return

    def respond(
        self,
        status: int,
        body: str,
        *,
        content_type: str = "text/plain; charset=utf-8",
        extra_headers: dict[str, str | list[str]] | None = None,
    ) -> None:
        """Send HTTP response with test contract headers.
        
        Appends X-Backend-Request-Id to every response, which is critical for
        E2E tests to prove whether a response came from cache (same request_id
        across requests) or origin (different request_id per request).
        
        Args:
            status: HTTP status code
            body: Response body content (request_id will be appended)
            content_type: Content-Type header value
            extra_headers: Additional headers like Cache-Control or Set-Cookie
        """
        request_id = str(next(REQUEST_IDS))
        payload = (body + f"request_id={request_id}\n").encode("utf-8")

        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("X-Backend", "hostile")
        self.send_header("X-Backend-Request-Id", request_id)
        for name, value in (extra_headers or {}).items():
            if isinstance(value, list):
                for item in value:
                    self.send_header(name, item)
            else:
                self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)

    def respond_negotiated_encoding(self, plain: bytes) -> None:
        """Return plain, gzip, or zlib-wrapped deflate for the request coding.

        The body is the raw coding, not the text contract used by respond(),
        so a test can tell a deflate payload from plain text. X-Origin-AE is
        the Accept-Encoding this origin actually received.
        """
        request_id = str(next(REQUEST_IDS))
        accept_encoding = self.headers.get("Accept-Encoding") or ""
        headers = {
            "Cache-Control": "max-age=120",
            "Vary": "Accept-Encoding",
            "X-Origin-AE": accept_encoding or "none",
        }
        body = plain
        if "gzip" in accept_encoding.lower():
            headers["Content-Encoding"] = "gzip"
            body = gzip.compress(plain)
        elif "deflate" in accept_encoding.lower():
            headers["Content-Encoding"] = "deflate"
            body = zlib.compress(plain)

        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Backend", "hostile")
        self.send_header("X-Backend-Request-Id", request_id)
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)


def main() -> None:
    port = int(os.environ.get("PORT", "8080"))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    server.serve_forever()


if __name__ == "__main__":
    main()
