require "mux"
require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/process"
require "../src/prometheus/server"
require "../src/prometheus/golden"

# Golden signals for a Mux router. Mux does not expose the pattern it matched, so every
# route is wrapped with `service.instrument(template, ...)` and the `route` label is
# that template, never the raw path. Requests no route matched are recorded as `other`.
#
#   crystal run examples/mux.cr
#   curl -s localhost:8081/users/42 ; curl -s localhost:8081/nope
#   curl -s localhost:9464/metrics | grep golden_requests_total

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)
Prometheus.register_process(registry)
service = Prometheus::Golden::Service.new("mux-demo", registry)

router = Mux::Router.new

# Block form: returns a proc, pass it with `&`.
router.get("/users/:id", &service.instrument("/users/:id") do |context|
  context.response.print "user #{context.request.path_param("id")}\n"
end)

# Handler form, for routes implemented as `HTTP::Handler` classes.
class OrdersHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.status_code = 201
    context.response.print "order created\n"
  end
end

router.post("/orders", service.instrument("/orders", OrdersHandler.new))

# Anything the router did not match reaches the last handler: answer 404 and
# record it under the bounded route `other`.
app = HTTP::Server.new([router], &service.instrument("other") do |context|
  context.response.status_code = 404
  context.response.print "not found\n"
end)

metrics = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
spawn { metrics.listen }

address = app.bind_tcp("127.0.0.1", 8081)
puts "app on http://#{address}, metrics on http://127.0.0.1:9464/metrics"
app.listen
