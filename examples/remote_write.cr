require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/push"

# Pushes runtime metrics to a remote-write receiver every 15 seconds.
#
#   prometheus --web.enable-remote-write-receiver
#   REMOTE_WRITE_URL=http://localhost:9090/api/v1/write crystal run examples/remote_write.cr

registry = Prometheus::Registry.new
Prometheus.register_runtime(registry)

writer = Prometheus::Push::RemoteWrite.new(
  ENV.fetch("REMOTE_WRITE_URL", "http://localhost:9090/api/v1/write"),
  external_labels: {"instance" => System.hostname},
  on_error: ->(ex : Exception) { STDERR.puts "remote write failed: #{ex.message}"; nil })

writer.push(registry) # one synchronous push
writer.start(registry, 15.seconds)
sleep
