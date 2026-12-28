# Golden signals

`prometheus/golden` gives every service the same instrumentation, so dashboards and alerts
are written once and work everywhere. It implements the four golden signals from the Google
SRE book plus two derived methods.

- **Golden signals**: Is the service healthy? Covers latency, traffic, errors, saturation.
- **RED** (requests): Are requests healthy? Covers rate, errors, duration.
- **USE** (resources): Is a resource healthy? Covers utilization, saturation, errors.

## Metrics

- **Latency**: `golden_request_duration_seconds` (histogram)
  - labels: `service`, `route`, `method`, `outcome` = `success`/`error`
- **Traffic**: `golden_requests_total`
  - labels: `service`, `route`, `method`, `status` (`2xx`.. or `ok`/`error`)
- **Errors**: `golden_errors_total`
  - labels: `service`, `route`, `method`, `kind` (`exception`, `http_5xx`, `timeout`, ...)
- **Saturation**: `golden_saturation_ratio`
  - labels: `service`, `resource` (0..1, above 1 means overloaded)
- **Saturation**: `golden_in_flight_requests`
  - labels: `service`
- **USE**: `golden_resource_utilization_ratio`, `golden_resource_saturation`, `golden_resource_errors_total`
  - labels: `service`, `resource`

Latency is split by `outcome` because failed requests are often much faster (or slower) than
successful ones and would distort the percentiles.

## Usage

```crystal
registry = Prometheus::Registry.new
service = Prometheus::Golden::Service.new("api", registry)

# 1. HTTP: routes must be templates, never raw paths
handler = Prometheus::Golden::Handler.new(service, ["/", "/orders", "/orders/:id"])

# 2. Any unit of work
service.observe("send_mail") do |call|
  deliver || (call.error_kind = "smtp"; call.status = "error")
end

# 3. Saturation, evaluated at scrape time
service.saturation("worker_pool") { busy.to_f / pool_size }
service.saturation("disk", 0.4)

# 4. USE method for resources
db = service.resource("db_pool")
db.utilization = in_use.to_f / size
db.saturation = waiters
db.error
```

Exceptions raised inside `observe` are recorded (`kind="exception"`, status `error`) and re-raised.

### Middleware for HTTP frameworks

All variants record the same metrics. They differ in where the `route` label comes from, and in
every case it is a registered template, never `request.path`.

- **Plain `HTTP::Server`**: `Golden::Handler.new(service, routes)` is an `HTTP::Handler`. You list the
  templates (`/orders/:id`) and it maps each request path to one of them, or `other`.
- **Kemal**: `require "prometheus/golden/kemal"` and `add_handler Golden::Handler.kemal(service)`.
  The route is the template Kemal matched (`/users/:id`). Unrouted requests (404, static files)
  become `other`, and exceptions raised by routes are counted as errors.
- **Mux** (`threez/mux.cr` >= 0.2.0): `require "prometheus/golden/mux"` and put `Golden::Handler.mux(service)`
  in front of the router. The route is the template Mux matched (`/users/:id`). Unrouted requests
  become `other`, and exceptions raised by routes are counted as errors.
- **Any other framework**: give `Golden::Handler.new(service) { |context| ... }` a block that returns
  the matched template, or `nil` for "not found". The block runs after the request was handled, also
  when it raised, and a block that raises is treated as `nil`.
- **Routers that hide the matched pattern**: wrap each handler with `service.instrument(template, handler)`,
  or the block form `service.instrument(template) { |context| ... }` which returns a proc you can pass with `&`.

```crystal
# Kemal
require "kemal"
require "prometheus/golden/kemal"

service = Prometheus::Golden::Service.new("api")
add_handler Prometheus::Golden::Handler.kemal(service)
get("/users/:id") { |env| env.params.url["id"] }
Kemal.run

# Mux
require "mux"
require "prometheus/golden/mux"

service = Prometheus::Golden::Service.new("api")
router = Mux::Router.new
router.get("/users/:id") { |context| show_user(context) }
router.post("/orders", OrdersHandler.new)
server = HTTP::Server.new([Prometheus::Golden::Handler.mux(service), router])

# Any framework that exposes its matched route
handler = Prometheus::Golden::Handler.new(service) { |context| MyRouter.matched_template(context) } # your router API
```

Runnable versions: [examples/mux.cr](../examples/mux.cr) and [examples/kemal.cr](../examples/kemal.cr).

Only `prometheus/golden/kemal` requires Kemal and only `prometheus/golden/mux` requires Mux; add the
framework to your own `shard.yml`. The core shard has no runtime dependencies, and `prometheus/golden` does not load Kemal or Mux.

### Cardinality safety

`route` and `method` are labels, so they must stay bounded. `Golden::Handler` maps request paths to
the templates you pass in (`/orders/:id`, where `:name` matches one non-empty segment) and uses
`other` for everything else; unknown HTTP methods become `other`. If you call `observe` yourself,
pass a template, not `request.path`. The per-metric `max_series` cap is the last line of defence.

## Queries

```promql
# Traffic: requests per second per service
sum by (service) (rate(golden_requests_total[5m]))

# Errors: error ratio
sum by (service) (rate(golden_errors_total[5m]))
  / sum by (service) (rate(golden_requests_total[5m]))

# Latency: p99 of successful requests
histogram_quantile(0.99,
  sum by (service, le) (rate(golden_request_duration_seconds_bucket{outcome="success"}[5m])))

# Saturation: worst resource per service
max by (service) (golden_saturation_ratio)
```

## Alerts

`guides/prometheus-rules.yml` contains recording rules and multi-window burn-rate alerts for a
99.9 % availability SLO (page when the 30-day error budget burns 14.4x too fast over 5m and 1h,
ticket at 6x over 30m and 6h), a latency alert and a saturation alert. Adjust the SLO target and
thresholds to your service.
