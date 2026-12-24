module Prometheus
  # Holds collectors and gathers their metric families.
  #
  # Prefer an explicit registry per application component; `Registry.default`
  # exists for convenience.
  class Registry
    @@default : Registry?

    def self.default : Registry
      @@default ||= new
    end

    def initialize
      @collectors = [] of Collector
      @names = Set(String).new
      @mutex = Mutex.new
    end

    # Registers a collector. Raises `DuplicateError` if a family name is taken.
    def register(collector : T) : T forall T
      names = collector.family_names
      @mutex.synchronize do
        if taken = names.find { |candidate| @names.includes?(candidate) }
          raise DuplicateError.new("metric #{taken.inspect} is already registered")
        end
        @names.concat(names)
        @collectors << collector
      end
      collector
    end

    def unregister(collector : Collector) : Bool
      @mutex.synchronize do
        return false unless @collectors.delete(collector)
        collector.family_names.each { |family_name| @names.delete(family_name) }
        true
      end
    end

    def counter(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES) : Counter
      register Counter.new(name, help, labels, max_series)
    end

    def gauge(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES) : Gauge
      register Gauge.new(name, help, labels, max_series)
    end

    def untyped(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES) : Untyped
      register Untyped.new(name, help, labels, max_series)
    end

    def histogram(name : String, help : String, labels : Array(String) = [] of String,
                  buckets : Array(Float64) = Histogram::DEFAULT_BUCKETS, max_series : Int32 = Metric::DEFAULT_MAX_SERIES) : Histogram
      register Histogram.new(name, help, labels, buckets, max_series)
    end

    def summary(name : String, help : String, labels : Array(String) = [] of String,
                quantiles : Array(Float64) = Summary::DEFAULT_QUANTILES, window : Int32 = Summary::DEFAULT_WINDOW,
                max_series : Int32 = Metric::DEFAULT_MAX_SERIES) : Summary
      register Summary.new(name, help, labels, quantiles, window, max_series)
    end

    def info(name : String, help : String, labels : Hash(String, String) = {} of String => String) : Info
      register Info.new(name, help, labels)
    end

    def state_set(name : String, help : String, states : Array(String)) : StateSet
      register StateSet.new(name, help, states)
    end

    # Collects all families, sorted by name. If any metric refused series
    # because of its cardinality cap, `prometheus_dropped_series_total` is added.
    def gather : Array(MetricFamily)
      collectors = @mutex.synchronize { @collectors.dup }
      families = [] of MetricFamily
      dropped = [] of {String, Int64}
      collectors.each do |collector|
        families.concat(collector.collect)
        if (n = collector.dropped_series) > 0
          dropped << {collector.family_names.first, n}
        end
      end
      unless dropped.empty?
        family = MetricFamily.new("prometheus_dropped_series_total",
          "Series not recorded because the metric reached its cardinality cap.", MetricType::Counter)
        dropped.each { |name, count| family.add("prometheus_dropped_series_total", count.to_f64, [{"metric", name}]) }
        families << family
      end
      families.sort_by!(&.name)
    end
  end

  # The process wide default registry.
  def self.default : Registry
    Registry.default
  end
end
