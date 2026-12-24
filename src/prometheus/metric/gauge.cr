module Prometheus
  class GaugeChild
    @value = AtomicFloat.new

    def set(value : Number) : Nil
      @value.set(value.to_f64)
    end

    def inc(by : Number = 1) : Nil
      @value.add(by.to_f64)
    end

    def dec(by : Number = 1) : Nil
      @value.add(-by.to_f64)
    end

    def set_to_current_time : Nil
      set(Time.utc.to_unix_ms / 1000.0)
    end

    # Increments while the block runs, decrements afterwards.
    def track_inprogress(& : -> T) : T forall T
      inc
      begin
        yield
      ensure
        dec
      end
    end

    # Sets the gauge to the duration of the block in seconds.
    def time(& : -> T) : T forall T
      start = Time.instant
      begin
        yield
      ensure
        set((Time.instant - start).total_seconds)
      end
    end

    def value : Float64
      @value.get
    end
  end

  # A value that can go up and down, e.g. queue depth.
  class Gauge < Metric(GaugeChild)
    alias Child = GaugeChild

    def set(value : Number) : Nil
      default.set(value)
    end

    def inc(by : Number = 1) : Nil
      default.inc(by)
    end

    def dec(by : Number = 1) : Nil
      default.dec(by)
    end

    def set_to_current_time : Nil
      default.set_to_current_time
    end

    def track_inprogress(& : -> T) : T forall T
      default.track_inprogress { yield }
    end

    def time(& : -> T) : T forall T
      default.time { yield }
    end

    def value : Float64
      default.value
    end

    protected def new_child : Child
      Child.new
    end

    protected def metric_type : MetricType
      MetricType::Gauge
    end

    protected def collect_child(family : MetricFamily, labels : LabelPairs, child : Child) : Nil
      family.add(@name, child.value, labels)
    end
  end

  # A metric of unknown type (`untyped` / OpenMetrics `unknown`), mostly useful
  # when bridging values from other systems.
  class Untyped < Metric(GaugeChild)
    def set(value : Number) : Nil
      default.set(value)
    end

    def value : Float64
      default.value
    end

    protected def new_child : GaugeChild
      GaugeChild.new
    end

    protected def metric_type : MetricType
      MetricType::Untyped
    end

    protected def collect_child(family : MetricFamily, labels : LabelPairs, child : GaugeChild) : Nil
      family.add(@name, child.value, labels)
    end
  end
end
