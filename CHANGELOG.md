# Changelog

## 0.4.0 (2026-12-28)

- Golden signals: `Golden::Handler.mux` (`require "prometheus/golden/mux"`) uses the route template Mux matched, so routes no longer have to be wrapped with `Service#instrument`; requires mux >= 0.2.0

## 0.3.1 (2026-12-27)

- Fix OpenMetrics output: quotes in HELP are escaped, `_created` series follow their own label set instead of the whole family, and timestamps before 1970 are correct
- Security: parsing no longer takes quadratic time for input with many distinct metric names
- Parser: out of range OpenMetrics timestamps and invalid UTF-8 in metric names raise `ParseError` instead of `OverflowError`/`ArgumentError`
- Parser: counters without `_total` suffix in the text format keep their type instead of becoming an empty `<name>_total` counter plus an untyped family
- Remote write: a series with a label that is also an external label keeps its own value; the duplicate label made receivers reject the batch
- Remote write: `#stop` no longer blocks forever when called twice, from `on_error`, or after `on_error` raised
- `Snappy.decode` raises `Snappy::Error` for all corrupt lengths and offsets, not `ArgumentError` or `OverflowError`
- `StateSet` rejects names containing `:`; they became an invalid label name that made Prometheus drop the whole scrape
- Server: `gzip;q=0` disables compression, authentication schemes are case-insensitive, and `#listen` works again after a failed bind

## 0.3.0 (2026-12-25)

- Constant labels: `Registry.new(const_labels)` for every series, `const_labels:` per metric
- OpenMetrics units: `unit:` on metrics (`# UNIT`, name suffix validated), read by the parser
- OpenMetrics `_created` series for counters, histograms and summaries; the parser keeps them in `MetricFamily#created`
- Custom collectors: `Registry#collect` with `Const::Sink`, `Const.gauge`/`counter`/`untyped`, `FuncCollector`
- Integration: Prometheus scrapes our exposition server in text and OpenMetrics and ingests every metric type and the unit
- Examples for Kemal and Mux (`examples/kemal.cr`, `examples/mux.cr`); CI compiles all examples

## 0.2.0 (2026-12-24)

- Golden signals: `Golden::Handler` accepts a route resolver block for frameworks that know the matched route
- Golden signals: `Golden::Handler.kemal` (`require "prometheus/golden/kemal"`) uses Kemal's matched route template
- Golden signals: `Service#instrument` and `Golden::RouteHandler` wrap per-route handlers, e.g. for Mux
- Golden signals: `Service#observe_http` records one HTTP exchange; `Call#route` lets routers set the template late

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
