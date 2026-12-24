require "../src/prometheus"

# Micro benchmarks of the hot paths. Run with `make bench` (uses --release).

def measure(name : String, iterations : Int32, & : ->)
  GC.collect
  before = GC.stats.total_bytes
  start = Time.instant
  iterations.times { yield }
  elapsed = Time.instant - start
  allocated = GC.stats.total_bytes - before
  printf("%-34s %8.1f ns/op  %6.2f bytes/op\n", name, elapsed.total_nanoseconds / iterations, allocated.to_f / iterations)
end

registry = Prometheus::Registry.new
counter = registry.counter("bench", "b")
labelled = registry.counter("bench_labelled", "b", ["code"]).labels("200")
gauge = registry.gauge("bench_gauge", "g")
histogram = registry.histogram("bench_hist", "h")
child = registry.histogram("bench_hist_child", "h", ["m"]).labels("GET")
lookup = registry.counter("bench_lookup", "b", ["code"])

n = 5_000_000
measure("counter.inc", n) { counter.inc }
measure("counter child.inc", n) { labelled.inc }
measure("gauge.inc", n) { gauge.inc }
measure("histogram.observe", n) { histogram.observe(0.123) }
measure("histogram child.observe", n) { child.observe(0.123) }
measure("counter.labels(..).inc (lookup)", 1_000_000) { lookup.labels("200").inc }
