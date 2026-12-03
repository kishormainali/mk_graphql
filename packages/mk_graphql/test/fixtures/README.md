TEST-ONLY fixtures. `localhost_key.pem` is a throwaway private key used only by
test/ssl_pinning_test.dart; never use it anywhere else.

`localhost_cert.pem` expires 2028-01-03 (397 days: macOS rejects longer-lived
leaf certs). Regenerate from packages/mk_graphql:

    openssl req -x509 -newkey rsa:2048 -nodes -days 397 -subj /CN=localhost \
      -keyout test/fixtures/localhost_key.pem -out test/fixtures/localhost_cert.pem \
      -addext subjectAltName=DNS:localhost,IP:127.0.0.1 \
      -addext extendedKeyUsage=serverAuth -addext basicConstraints=critical,CA:TRUE
