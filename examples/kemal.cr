require "kemal"
require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/process"
require "../src/prometheus/server"
require "../src/prometheus/golden/kemal"

# Golden signals for a Kemal app. `Handler.kemal` reads the route template Kemal matched
# (`/users/:id`), so the `route` label stays bounded; requests Kemal did not route
# (404, static files) are recorded as `other`, and exceptions in routes count as errors.
#
#   crystal run examples/kemal.cr
#   curl -s localhost:8082/users/42 ; curl -s localhost:8082/boom ; curl -s localhost:8082/nope
#   curl -s localhost:9464/metrics | grep golden_requests_total

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)
Prometheus.register_process(registry)
service = Prometheus::Golden::Service.new("kemal-demo", registry)

add_handler Prometheus::Golden::Handler.kemal(service)

get "/users/:id" do |env|
  "user #{env.params.url["id"]}\n"
end

get "/boom" do
  raise "something broke" # counted as golden_errors_total{kind="exception"}
end

# Expose metrics on a separate, loopback-only port instead of a Kemal route.
metrics = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
spawn { metrics.listen }

Kemal.config.host_binding = "127.0.0.1"
Kemal.config.port = 8082
Kemal.run
