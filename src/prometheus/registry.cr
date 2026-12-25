module Prometheus
  # Holds collectors and gathers their metric families.
  #
  # Prefer an explicit registry per application component; `Registry.default`
  # exists for convenience.
  class Registry
    @@default : Registry?
    @const_pairs : LabelPairs

    def self.default : Registry
      @@default ||= new
    end

    # Labels added to every series gathered from this registry (e.g. `{"env" => "prod"}`).
    # A series that already has a label of the same name keeps its own value.
    getter const_labels : Hash(String, String)

    def initialize(const_labels : Hash(String, String) = {} of String => String)
      @const_labels = const_labels.dup
      @const_pairs = Names.validate_const_labels!(@const_labels)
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

    def counter(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES,
                *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String) : Counter
      register Counter.new(name, help, labels, max_series, unit: unit, const_labels: const_labels)
    end

    def gauge(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES,
              *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String) : Gauge
      register Gauge.new(name, help, labels, max_series, unit: unit, const_labels: const_labels)
    end

    def untyped(name : String, help : String, labels : Array(String) = [] of String, max_series : Int32 = Metric::DEFAULT_MAX_SERIES,
                *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String) : Untyped
      register Untyped.new(name, help, labels, max_series, unit: unit, const_labels: const_labels)
    end

    def histogram(name : String, help : String, labels : Array(String) = [] of String,
                  buckets : Array(Float64) = Histogram::DEFAULT_BUCKETS, max_series : Int32 = Metric::DEFAULT_MAX_SERIES,
                  *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String) : Histogram
      register Histogram.new(name, help, labels, buckets, max_series, unit: unit, const_labels: const_labels)
    end

    def summary(name : String, help : String, labels : Array(String) = [] of String,
                quantiles : Array(Float64) = Summary::DEFAULT_QUANTILES, window : Int32 = Summary::DEFAULT_WINDOW,
                max_series : Int32 = Metric::DEFAULT_MAX_SERIES,
                *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String) : Summary
      register Summary.new(name, help, labels, quantiles, window, max_series, unit: unit, const_labels: const_labels)
    end

    def info(name : String, help : String, labels : Hash(String, String) = {} of String => String) : Info
      register Info.new(name, help, labels)
    end

    def state_set(name : String, help : String, states : Array(String)) : StateSet
      register StateSet.new(name, help, states)
    end

    # Registers a collector backed by a block that is evaluated at scrape time.
    # `names` are the families the block may emit (see `Const::Sink`).
    def collect(*names : String, &block : Const::Sink ->) : FuncCollector
      register FuncCollector.new(names.to_a, &block)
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
      families = families.map { |gathered| with_const_labels(gathered) } unless @const_pairs.empty?
      families.sort_by!(&.name)
    end

    # Returns a copy of `family` with the registry's constant labels appended.
    # A copy, because custom collectors may hand out cached families.
    private def with_const_labels(family : MetricFamily) : MetricFamily
      copy = MetricFamily.new(family.name, family.help, family.type, unit: family.unit)
      family.samples.each { |sample| copy.samples << labelled(sample) }
      family.created.each { |sample| copy.created << labelled(sample) }
      copy
    end

    private def labelled(sample : Sample) : Sample
      extra = @const_pairs.reject { |name, _| sample.labels.any? { |label, _| label == name } }
      Sample.new(sample.name, sample.value, sample.labels + extra, sample.timestamp)
    end
  end

  # The process wide default registry.
  def self.default : Registry
    Registry.default
  end
end
