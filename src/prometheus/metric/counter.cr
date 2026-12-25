module Prometheus
  class CounterChild
    # Creation time in seconds since the epoch (OpenMetrics `_created`).
    getter created : Float64 = Time.utc.to_unix_f
    @ints = AtomicCount.new
    @floats = AtomicFloat.new

    # Increases the counter. Raises `ArgumentError` for negative values.
    def inc(by : Int = 1) : Nil
      raise ArgumentError.new("counters can only increase") if by < 0
      @ints.add(by.to_i64)
    end

    def inc(by : Float) : Nil
      raise ArgumentError.new("counters can only increase") unless by >= 0
      @floats.add(by.to_f64)
    end

    def value : Float64
      @ints.get.to_f64 + @floats.get
    end
  end

  # A monotonically increasing value, e.g. requests served.
  #
  # The name is normalized to end in `_total`.
  #
  # ```
  # requests = Prometheus::Counter.new("http_requests_total", "Requests", ["code"])
  # ok = requests.labels("200") # keep the child on hot paths
  # ok.inc
  # ```
  class Counter < Metric(CounterChild)
    alias Child = CounterChild

    def inc(by : Int | Float = 1) : Nil
      default.inc(by)
    end

    def value : Float64
      default.value
    end

    protected def unit_base_name : String
      @name.rchop("_total")
    end

    protected def normalize_name(name : String) : String
      name.ends_with?("_total") ? name : "#{name}_total"
    end

    protected def new_child : Child
      Child.new
    end

    protected def metric_type : MetricType
      MetricType::Counter
    end

    protected def collect_child(family : MetricFamily, labels : LabelPairs, child : Child) : Nil
      family.add(@name, child.value, labels)
      family.add_created("#{@name.rchop("_total")}_created", child.created, labels)
    end
  end
end
