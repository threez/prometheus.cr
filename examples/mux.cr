require "mux"
require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/process"
require "../src/prometheus/server"
require "../src/prometheus/golden/mux"

# Golden signals for a Mux router. `Handler.mux` reads the route template Mux matched
# (`/users/:id`), so the `route` label stays bounded; requests no route matched are
# recorded as `other`, and exceptions in routes count as errors.
#
#   crystal run examples/mux.cr
#   curl -s localhost:8081/users/42 ; curl -s localhost:8081/nope
#   curl -s localhost:9464/metrics | grep golden_requests_total

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)
Prometheus.register_process(registry)
service = Prometheus::Golden::Service.new("mux-demo", registry)

router = Mux::Router.new

router.get("/users/:id") do |context|
  context.response.print "user #{context.request.path_param("id")}\n"
end

class OrdersHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.status_code = 201
    context.response.print "order created\n"
  end
end

router.post("/orders", OrdersHandler.new)

# In front of the router, so it sees every request, including unmatched ones (404).
app = HTTP::Server.new([Prometheus::Golden::Handler.mux(service), router])

metrics = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
spawn { metrics.listen }

address = app.bind_tcp("127.0.0.1", 8081)
puts "app on http://#{address}, metrics on http://127.0.0.1:9464/metrics"
app.listen
