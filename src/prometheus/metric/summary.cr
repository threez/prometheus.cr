module Prometheus
  class SummaryChild
    # Creation time in seconds since the epoch (OpenMetrics `_created`).
    getter created : Float64 = Time.utc.to_unix_f

    def initialize(@window : Int32)
      @ring = [] of Float64
      @next = 0
      @sum = 0.0
      @count = 0_i64
      @mutex = Mutex.new
    end

    def observe(value : Number) : Nil
      v = value.to_f64
      @mutex.synchronize do
        if @ring.size < @window
          @ring << v
        else
          @ring[@next] = v
          @next = (@next + 1) % @window
        end
        @sum += v
        @count += 1
      end
    end

    # Observes the duration of the block in seconds.
    def time(& : -> T) : T forall T
      start = Time.instant
      begin
        yield
      ensure
        observe((Time.instant - start).total_seconds)
      end
    end

    # Sorted snapshot of the window together with sum and count.
    def snapshot : {Array(Float64), Float64, Int64}
      @mutex.synchronize { {@ring.sort, @sum, @count} }
    end
  end

  # Tracks quantiles over a sliding window of the most recent observations,
  # plus a monotonic `_sum` and `_count`.
  #
  # Quantiles are exact over the last `window` observations and, like all
  # summary quantiles, cannot be aggregated across instances. Prefer
  # `Histogram` unless you need client-side quantiles.
  class Summary < Metric(SummaryChild)
    alias Child = SummaryChild
    DEFAULT_QUANTILES = [0.5, 0.9, 0.99]
    DEFAULT_WINDOW    = 1024

    getter quantiles : Array(Float64)
    getter window : Int32

    def initialize(name : String, help : String, label_names : Array(String) = [] of String,
                   @quantiles : Array(Float64) = DEFAULT_QUANTILES, @window : Int32 = DEFAULT_WINDOW,
                   max_series : Int32 = DEFAULT_MAX_SERIES,
                   *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String)
      raise ArgumentError.new("window must be positive") unless @window > 0
      @quantiles.each do |quantile|
        raise ArgumentError.new("quantile #{quantile} must be within 0..1") unless 0.0 <= quantile <= 1.0
      end
      super(name, help, label_names, max_series, unit: unit, const_labels: const_labels)
    end

    def observe(value : Number) : Nil
      default.observe(value)
    end

    def time(& : -> T) : T forall T
      default.time { yield }
    end

    protected def reserved_label_names : Array(String)
      ["quantile"]
    end

    protected def new_child : Child
      Child.new(@window)
    end

    protected def metric_type : MetricType
      MetricType::Summary
    end

    protected def collect_child(family : MetricFamily, labels : LabelPairs, child : Child) : Nil
      sorted, sum, count = child.snapshot
      @quantiles.each do |quantile|
        value = sorted.empty? ? Float64::NAN : sorted[((quantile * sorted.size).ceil.to_i - 1).clamp(0, sorted.size - 1)]
        family.add(@name, value, labels + [{"quantile", Names.format_value(quantile)}])
      end
      family.add("#{@name}_sum", sum, labels)
      family.add("#{@name}_count", count.to_f64, labels)
      family.add_created("#{@name}_created", child.created, labels)
    end
  end
end
