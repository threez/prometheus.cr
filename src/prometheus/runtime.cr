require "./../prometheus"

module Prometheus
  # Metrics about the Crystal runtime itself: garbage collector, fibers and
  # build information. Everything is read at scrape time; there is no cost on
  # the hot path.
  #
  # | Metric | Type | Source |
  # |---|---|---|
  # | `crystal_gc_heap_bytes` | gauge | `GC.stats.heap_size` |
  # | `crystal_gc_free_bytes` | gauge | `GC.stats.free_bytes` |
  # | `crystal_gc_unmapped_bytes` | gauge | `GC.stats.unmapped_bytes` |
  # | `crystal_gc_bytes_since_gc` | gauge | `GC.stats.bytes_since_gc` |
  # | `crystal_gc_non_gc_bytes` | gauge | `GC.prof_stats.non_gc_bytes` |
  # | `crystal_gc_allocated_bytes_total` | counter | `GC.stats.total_bytes` |
  # | `crystal_gc_collections_total` | counter | `GC.prof_stats.gc_no` |
  # | `crystal_fibers` | gauge | number of fibers (`Fiber.each`) |
  # | `crystal_info` | info | version, LLVM version, target triple, `-Dpreview_mt` |
  #
  # ```
  # registry = Prometheus::Registry.new
  # registry.register Prometheus::RuntimeCollector.new
  # ```
  class RuntimeCollector
    include Collector

    NAMES = [
      "crystal_gc_heap_bytes",
      "crystal_gc_free_bytes",
      "crystal_gc_unmapped_bytes",
      "crystal_gc_bytes_since_gc",
      "crystal_gc_non_gc_bytes",
      "crystal_gc_allocated_bytes_total",
      "crystal_gc_collections_total",
      "crystal_fibers",
      "crystal_info",
    ]

    def family_names : Array(String)
      NAMES.dup
    end

    def collect : Array(MetricFamily)
      stats = GC.stats
      prof = GC.prof_stats
      [
        gauge("crystal_gc_heap_bytes", "Size of the GC heap in bytes.", stats.heap_size),
        gauge("crystal_gc_free_bytes", "Free bytes in the GC heap.", stats.free_bytes),
        gauge("crystal_gc_unmapped_bytes", "Bytes in the GC heap returned to the OS.", stats.unmapped_bytes),
        gauge("crystal_gc_bytes_since_gc", "Bytes allocated since the last collection.", stats.bytes_since_gc),
        gauge("crystal_gc_non_gc_bytes", "Bytes allocated outside the GC heap by the collector.", prof.non_gc_bytes),
        counter("crystal_gc_allocated_bytes_total", "Total bytes allocated by the GC heap.", stats.total_bytes),
        counter("crystal_gc_collections_total", "Number of garbage collections.", prof.gc_no),
        gauge("crystal_fibers", "Number of fibers.", fiber_count),
        info,
      ]
    end

    private def fiber_count : Int32
      count = 0
      Fiber.each { count += 1 }
      count
    end

    private def gauge(name : String, help : String, value : Number) : MetricFamily
      MetricFamily.new(name, help, MetricType::Gauge).add(name, value.to_f64)
    end

    private def counter(name : String, help : String, value : Number) : MetricFamily
      MetricFamily.new(name, help, MetricType::Counter).add(name, value.to_f64)
    end

    private def info : MetricFamily
      labels = [
        {"version", Crystal::VERSION},
        {"llvm_version", Crystal::LLVM_VERSION},
        {"target", Crystal::TARGET_TRIPLE},
        {"preview_mt", {{ flag?(:preview_mt) ? "true" : "false" }}},
      ] of Tuple(String, String)
      MetricFamily.new("crystal_info", "Crystal build information.", MetricType::Info).add("crystal_info", 1.0, labels)
    end
  end

  # Registers the `RuntimeCollector` on `registry`.
  def self.register_runtime(registry : Registry = Registry.default) : RuntimeCollector
    registry.register RuntimeCollector.new
  end
end
