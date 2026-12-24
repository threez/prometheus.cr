module Prometheus
  # Anything a `Registry` can gather metric families from. All metric types and
  # the runtime/process collectors implement it.
  module Collector
    # Snapshot of the current state. Called at scrape time only.
    abstract def collect : Array(MetricFamily)

    # Names of the families this collector emits (used for duplicate detection).
    abstract def family_names : Array(String)

    # Number of series refused because of the cardinality cap.
    def dropped_series : Int64
      0_i64
    end
  end
end
