# Changelog

## 0.1.2 (2026-12-24)

- Docs: use lists instead of tables in the API doc comments (runtime, process and golden signals)

## 0.1.1 (2026-12-24)

- CI: integration tests run remote-write and the Pushgateway client against a real Prometheus and Pushgateway, and check the exposition with `promtool check metrics`
- Fix `make coverage` to report the project total instead of the first file
- Docs: use lists instead of tables in the README and golden signals guide

## 0.1.0 (2026-12-24)

- Core metric types: Counter, Gauge, Histogram, Summary, Info, StateSet, Untyped
- Registry with duplicate detection and per-metric cardinality cap (`prometheus_dropped_series_total`)
- Text format 0.0.4 and OpenMetrics 1.0 encoders
- Runtime (GC, fibers, build info) and process collectors (Linux, macOS, FreeBSD)
- Exposition server and `HTTP::Handler` with auth, TLS, gzip, content negotiation and concurrency cap
- Text/OpenMetrics parser and HTTP scraper
- Pushgateway and remote-write 1.0 clients (own protobuf and snappy implementation)
- Golden signals (latency, traffic, errors, saturation) with RED and USE helpers, route-safe HTTP handler
- Guides for golden signals, security hardening and alert rules
