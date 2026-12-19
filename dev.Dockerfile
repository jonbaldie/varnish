FROM debian:trixie-slim

WORKDIR /workspace
COPY install.sh ./
RUN bash install.sh --packages-only \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates curl git make openssl procps python3 shellcheck \
    && rm -rf /var/lib/apt/lists/* \
    && chown -R varnish:varnish /workspace /etc/varnish /var/lib/varnish \
    && ln -sf /workspace/embedded-default.vcl /etc/varnish/default.vcl \
    && ln -sf /workspace/cache-policy.vcl /etc/varnish/cache-policy.vcl \
    && ln -sf /workspace/render-vcl.sh /usr/local/bin/render-vcl \
    && ln -s /workspace/start.sh /start.sh

COPY --chown=varnish:varnish . .
ENV PYTHONDONTWRITEBYTECODE=1
USER varnish
RUN /usr/local/bin/render-vcl
CMD ["make", "test-dev"]
