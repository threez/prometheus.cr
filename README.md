# prometheus [![CI](https://github.com/threez/prometheus.cr/actions/workflows/ci.yml/badge.svg)](https://github.com/threez/prometheus.cr/actions/workflows/ci.yml) [![API](https://badgen.net/badge/api/documentation/green)](https://threez.github.io/prometheus.cr/)

A dependency-free Prometheus client for Crystal, built for control,
performance and security:

* **All metric types**: counter, gauge, histogram, summary, info, state set, untyped
* **Runtime metrics** of Crystal itself (GC, fibers, build info) and standard `process_*` metrics
* **Exposition**: text format 0.0.4 and OpenMetrics 1.0 with content negotiation, gzip, auth, TLS
* **Client**: a hardened text/OpenMetrics **parser** and an HTTP **scraper**
* **Push**: Pushgateway and **remote-write 1.0** (own protobuf + snappy, no native deps)
* **Golden signals**: standardized latency/traffic/errors/saturation, RED and USE helpers
* Lock-free hot path: counter `inc` ~1 ns, histogram `observe` ~3 ns, zero allocations
* Per-metric **cardinality cap**, validated names, correct escaping

## Installation

```yaml
dependencies:
  prometheus:
    github: threez/prometheus.cr
```

Requires Crystal >= 1.22.0. Only `require "prometheus"` loads the core; optional parts are required separately:

- `prometheus`: metrics, registry, encoders, parser
- `prometheus/runtime`: `RuntimeCollector` (GC, fibers, build info)
- `prometheus/process`: `ProcessCollector` (`process_*`)
- `prometheus/server`: `Server` (listener) and `Server::Handler`
- `prometheus/scraper`: `Scraper`
- `prometheus/push`: `Push::Pushgateway`, `Push::RemoteWrite`
- `prometheus/golden`: golden signals, `Golden::Handler` (plain `HTTP::Server`, or any router via a resolver block)
- `prometheus/golden/kemal`: `Golden::Handler.kemal` middleware for Kemal
- `prometheus/golden/mux`: `Golden::Handler.mux` middleware for [mux](https://github.com/threez/mux.cr) >= 0.2.0

## Quick start

```crystal
require "prometheus"
require "prometheus/runtime"
require "prometheus/process"
require "prometheus/server"

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)
Prometheus.register_process(registry)

requests = registry.counter("http_requests", "Requests served", ["code"])
latency = registry.histogram("http_request_duration_seconds", "Latency")

ok = requests.labels("200") # keep the child for hot paths
ok.inc
latency.time { handle_request }

# Loopback only by default, separate from your application port.
server = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
server.listen
```

```
$ curl -s localhost:9464/metrics | head
# HELP crystal_fibers Number of fibers.
# TYPE crystal_fibers gauge
crystal_fibers 4
...
```

## Metric types

```crystal
registry.counter("jobs", "Jobs run")                         # name becomes jobs_total
registry.gauge("queue_depth", "Queued jobs").set(12)
registry.histogram("size_bytes", "Sizes", buckets: Prometheus::Histogram.exponential_buckets(64.0, 4.0, 8))
registry.summary("duration_seconds", "Duration", quantiles: [0.5, 0.99], window: 2048)
registry.info("build", "Build information", {"version" => "1.2.3"}) # build_info{version="1.2.3"} 1
registry.state_set("mode", "Lifecycle", ["starting", "ready", "draining"]).only("ready")
registry.untyped("legacy", "Bridged value").set(3)
```

* **Counter** only increases (`inc`, `inc(2.5)`); negative values raise.
* **Gauge** has `set`, `inc`, `dec`, `set_to_current_time`, `track_inprogress { }` and `time { }`.
* **Histogram** buckets are fixed and cumulative; `+Inf` is implicit. Prefer it over summaries.
* **Summary** gives exact quantiles over the last `window` observations, plus `_sum`/`_count`.
  Quantiles can not be aggregated across instances.
* **Info** / **StateSet** are OpenMetrics types; the 0.0.4 format exposes them as gauges.

### Labels and cardinality

```crystal
c = registry.counter("requests", "Requests", ["method", "code"])
c.labels("GET", "200").inc
```

`labels` takes a mutex and allocates; on hot paths **keep the returned child**. Every metric
refuses new label combinations beyond `max_series` (default 10 000). Refused series are not
recorded and are counted in `prometheus_dropped_series_total{metric=...}` so a runaway label
(user ids, raw URLs) can not exhaust memory. **Never put unbounded values into labels.**

### Constant labels, units and `_created`

```crystal
# Added to every series gathered from this registry (a series keeps its own value on collision)
registry = Prometheus::Registry.new({"env" => "prod", "region" => "eu"})

# Per-metric constant labels, and an OpenMetrics unit; the name must end in the unit
latency = registry.histogram("http_request_duration_seconds", "Latency",
  const_labels: {"service" => "api"}, unit: "seconds")
```

- The unit is written as `# UNIT` in OpenMetrics and ignored by the text format.
- OpenMetrics output also carries `<name>_created` for counters, histograms and summaries, so
  Prometheus can detect resets precisely. The text format never includes it.
- The parser keeps both: `MetricFamily#unit` and `MetricFamily#created`.

### Metrics computed at scrape time

Use `registry.collect` for values you do not keep in a metric object, such as a queue length or a
counter owned by another library. Declare the family names up front; emitting an undeclared name
raises, and duplicates are detected as for any other metric.

```crystal
registry.collect("app_queue_depth", "app_jobs_done_total") do |sink|
  sink.gauge("app_queue_depth", "Jobs waiting.", queue.size)
  sink.counter("app_jobs_done_total", "Jobs done.", done.get, {"queue" => "default"})
end
```

`Prometheus::Const.gauge`/`counter`/`untyped` build single-sample families for custom
`Collector` implementations.

## Runtime and process metrics

- `crystal_gc_heap_bytes`, `_free_bytes`, `_unmapped_bytes`, `_bytes_since_gc`, `_non_gc_bytes`: GC heap state
- `crystal_gc_allocated_bytes_total`: total bytes allocated
- `crystal_gc_collections_total`: number of collections
- `crystal_fibers`: live fibers
- `crystal_info{version,llvm_version,target,preview_mt}`: build info
- `process_cpu_seconds_total`, `process_start_time_seconds`: all platforms
- `process_resident_memory_bytes`, `process_virtual_memory_bytes`: Linux
- `process_max_resident_memory_bytes`: other Unix (peak RSS via `getrusage`)
- `process_open_fds`: Linux, macOS
- `process_max_fds`: Unix

Everything is read at scrape time; the collectors cost nothing between scrapes.

## Exposition server

`Prometheus::Server::Handler` is an `HTTP::Handler`; `Prometheus::Server` is a ready listener.
Defaults are conservative: bind `127.0.0.1`, at most 4 concurrent scrapes, request line/header
size limits. Options: `bearer_token`, `basic_auth`, `tls` (an `OpenSSL::SSL::Context::Server`),
`path`, `gzip`. OpenMetrics is served when the `Accept` header asks for it.
It also exports `prometheus_http_requests_total{code}` and `prometheus_scrape_duration_seconds`.

Mounting on a router (for example [mux](https://github.com/threez/mux.cr)):

```crystal
exporter = Prometheus::Server::Handler.new(registry, bearer_token: token)
mux.get("/metrics") { |context| exporter.serve(context) }
```

See [guides/security.md](guides/security.md) for hardening advice.

## Client: parser and scraper

```crystal
families = Prometheus::Scraper.new("http://svc:9464/metrics", bearer_token: "t").scrape
families.each { |family| puts "#{family.name} #{family.type} #{family.samples.size}" }

Prometheus::Parser.new(openmetrics: false).parse(text)
```

The parser bounds line length (1 MiB) and the number of series (1 000 000), validates names and
reports `Prometheus::ParseError` with line numbers. Exemplars are dropped.

## Push

```crystal
require "prometheus/push"

# Batch jobs
gateway = Prometheus::Push::Pushgateway.new("http://pushgateway:9091", job: "nightly", grouping: {"instance" => "db1"})
gateway.push(registry)

# Any remote-write 1.0 receiver (Prometheus, Mimir, Thanos, VictoriaMetrics, ...)
writer = Prometheus::Push::RemoteWrite.new("http://mimir:9009/api/v1/push",
  external_labels: {"env" => "prod"}, bearer_token: token,
  on_error: ->(ex : Exception) { Log.warn(exception: ex) { "remote write failed" }; nil })
writer.start(registry, 15.seconds)
```

Remote write batches series (`batch_size`, default 500) and retries network errors, 5xx and 429 with
exponential backoff; other 4xx answers fail immediately. Snappy is emitted as literal blocks (always
valid, no compression); the decoder implements the full format.

## Golden signals

```crystal
require "prometheus/golden"

service = Prometheus::Golden::Service.new("api", registry)
server = HTTP::Server.new([
  Prometheus::Golden::Handler.new(service, ["/", "/orders", "/orders/:id"]),
  app,
])
service.saturation("worker_pool") { busy.to_f / pool_size }
```

Fixed names and labels for latency, traffic, errors and saturation, plus RED and USE helpers and
ready-made alert rules. Middleware is available for plain `HTTP::Server`, Kemal and Mux, or any
framework that exposes its matched route. See [guides/golden-signals.md](guides/golden-signals.md).

## Development

```
make fmtcheck lint spec      # what CI runs
crystal spec -Dpreview_mt    # also run multi-threaded
make bench                   # hot path benchmark
make coverage                # needs kcov, fails below 90 %
```

## License

MIT
