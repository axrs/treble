#!/bin/sh
# Makes the TLS certificates of the PinnedWire tests again.
#
# macOS refuses a server certificate that has no serverAuth usage, or that
# is valid for more than 825 days. Thus the certificates expire. Run this
# script before the date that `openssl x509 -in cert.pem -noout -enddate`
# shows. The tests use cert.pem also as a client certificate, so it also has
# the clientAuth usage.
set -eu
cd "$(dirname "$0")"
for name in "" "other_"; do
  openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 825 \
    -keyout "${name}key.pem" -out "${name}cert.pem" \
    -subj /CN=localhost \
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "extendedKeyUsage=serverAuth,clientAuth"
done
