require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/process"
require "../src/prometheus/server"
require "../src/prometheus/golden"

# Instrumented HTTP app plus a metrics listener on a separate, loopback-only port.
#
#   crystal run examples/server.cr
#   curl -s localhost:9464/metrics
#   curl -s -H 'Authorization: Bearer secret' localhost:9464/metrics   # with METRICS_TOKEN=secret

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)
Prometheus.register_process(registry)

service = Prometheus::Golden::Service.new("demo", registry)
service.saturation("gc_heap") { stats = GC.stats; 1.0 - stats.free_bytes.to_f / stats.heap_size }

app = HTTP::Server.new([
  Prometheus::Golden::Handler.new(service, ["/", "/hello/:name"]),
]) do |context|
  context.response.print "hello #{context.request.path}\n"
end

metrics = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
spawn { metrics.listen }

address = app.bind_tcp("127.0.0.1", 8080)
puts "app on http://#{address}, metrics on http://127.0.0.1:9464/metrics"
app.listen
