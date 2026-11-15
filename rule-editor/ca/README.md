# Private CA certificates

Put the certificate of a private or self-signed CA here (PEM) and set
`API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/<file>` in `../.env`: `compose.remote-rest.yaml` and
`compose.split-origin.yaml` mount this folder read-only at `/etc/cumba/upstream-ca`. Not needed for a certificate from a
public CA (the image's system bundle verifies it).
