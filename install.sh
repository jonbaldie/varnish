#!/bin/bash
set -eu

apt-get -y update
apt-get -y upgrade

varnish_package="varnish=7.7.0-3+deb13u2"
if [ "${1:-}" = "--packages-only" ]; then
    shift
    apt-get -y install --no-install-recommends "$varnish_package" "$@"
else
    apt-get -y install "$varnish_package"
    install -m 755 render-vcl.sh /usr/local/bin/render-vcl
    cp embedded-default.vcl /etc/varnish/default.vcl
    cp cache-policy.vcl /etc/varnish/cache-policy.vcl
    /usr/local/bin/render-vcl /etc/varnish/backend.vcl
fi

touch /etc/varnish/secret
