# Security notes

Metrics endpoints leak information (versions, route names, load, memory) and are a cheap
target for resource exhaustion. This shard is designed to make the safe setup the default.

## Exposition

* `Prometheus::Server` binds **127.0.0.1** unless you pass `host:`. Run it on its **own port**,
  not on the application listener, and restrict that port with a firewall or network policy.
* Use `bearer_token:` or `basic_auth:` when the port is reachable by anything but Prometheus.
  Credentials are compared in constant time (SHA-256 digests, so the length does not leak).
* Pass a `tls:` context (`OpenSSL::SSL::Context::Server`) to serve HTTPS; tokens are sent in
  clear text over plain HTTP.
* Scrapes are bounded: at most `max_concurrent` (default 4) run at once, others get `503`;
  request line (4 KiB) and header (8 KiB) sizes are limited. The stdlib HTTP server has no
  read timeout, so put the port behind a firewall or reverse proxy that enforces one.

## Cardinality

Unbounded label values (user ids, raw URLs, error messages) are the classic way to exhaust
memory. Every metric has a `max_series` cap (default 10 000); excess series are dropped and
counted in `prometheus_dropped_series_total`. `Golden::Handler` maps paths to templates and
uses `other` for everything else. Alert on `prometheus_dropped_series_total` (see
`guides/prometheus-rules.yml`).

## Names and escaping

Metric and label names are validated at registration (`[a-zA-Z_:][a-zA-Z0-9_:]*`, labels without
`:` and without the reserved `__` prefix). Label values and HELP text are escaped by the
encoders, so values containing quotes, backslashes or newlines can not break out of the format.

## Parsing untrusted input

`Parser` and `Scraper` limit line length (1 MiB), series count (1 000 000) and, for the scraper,
body size (16 MiB) and time (10 s connect/read). Lower them for untrusted targets. The scraper
only speaks `http`/`https` and does not follow redirects.

## Push

`RemoteWrite` and `Pushgateway` accept `bearer_token`/`basic_auth` and a TLS client context. Use
`https` URLs for anything that crosses a network you do not control. Error messages include at
most the first 200 bytes of the receiver's answer.

## Dependencies

The shard has no runtime dependencies besides Crystal's standard library (`http`, `openssl` for
hashing/TLS, `compress/gzip`).
