module Prometheus
  class HistogramChild
    getter buckets : Array(Float64)
    # Creation time in seconds since the epoch (OpenMetrics `_created`).
    getter created : Float64 = Time.utc.to_unix_f

    def initialize(@buckets : Array(Float64))
      @counts = Array(AtomicCount).new(@buckets.size + 1) { AtomicCount.new }
      @sum = AtomicFloat.new
    end

    def observe(value : Number) : Nil
      v = value.to_f64
      index = @buckets.bsearch_index { |bound| v <= bound } || @buckets.size
      @counts[index].add
      @sum.add(v)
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

    # Cumulative bucket counts (last entry is `+Inf`).
    def cumulative_counts : Array(Int64)
      total = 0_i64
      @counts.map { |cell| total += cell.get }
    end

    def count : Int64
      @counts.sum(0_i64, &.get)
    end

    def sum : Float64
      @sum.get
    end
  end

  # Samples observations into configurable cumulative buckets.
  #
  # Observing is lock free: one atomic increment for the bucket (binary search)
  # plus a compare-and-swap for the sum.
  class Histogram < Metric(HistogramChild)
    alias Child = HistogramChild
    # Default buckets, suited for request latencies in seconds.
    DEFAULT_BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0]

    # `count` buckets starting at `start`, each `width` wider than the last.
    def self.linear_buckets(start : Float64, width : Float64, count : Int32) : Array(Float64)
      raise ArgumentError.new("count must be positive") unless count > 0
      Array(Float64).new(count) { |index| start + width * index }
    end

    # `count` buckets starting at `start`, each `factor` times the last.
    def self.exponential_buckets(start : Float64, factor : Float64, count : Int32) : Array(Float64)
      raise ArgumentError.new("count must be positive") unless count > 0
      raise ArgumentError.new("start must be positive") unless start > 0
      raise ArgumentError.new("factor must be greater than 1") unless factor > 1
      Array(Float64).new(count) { |index| start * factor**index }
    end

    getter buckets : Array(Float64)

    def initialize(name : String, help : String, label_names : Array(String) = [] of String,
                   buckets : Array(Float64) = DEFAULT_BUCKETS, max_series : Int32 = DEFAULT_MAX_SERIES,
                   *, unit : String? = nil, const_labels : Hash(String, String) = {} of String => String)
      bounds = buckets.dup
      bounds.pop if bounds.last? == Float64::INFINITY
      raise ArgumentError.new("histogram needs at least one bucket") if bounds.empty?
      bounds.each_with_index do |b, i|
        raise ArgumentError.new("bucket bounds must be numbers") if b.nan?
        raise ArgumentError.new("bucket bounds must be strictly increasing") if i > 0 && b <= bounds[i - 1]
      end
      @buckets = bounds
      super(name, help, label_names, max_series, unit: unit, const_labels: const_labels)
    end

    def observe(value : Number) : Nil
      default.observe(value)
    end

    def time(& : -> T) : T forall T
      default.time { yield }
    end

    protected def reserved_label_names : Array(String)
      ["le"]
    end

    protected def new_child : Child
      Child.new(@buckets)
    end

    protected def metric_type : MetricType
      MetricType::Histogram
    end

    protected def collect_child(family : MetricFamily, labels : LabelPairs, child : Child) : Nil
      cumulative = child.cumulative_counts
      @buckets.each_with_index do |bound, i|
        family.add("#{@name}_bucket", cumulative[i].to_f64, labels + [{"le", Names.format_value(bound)}])
      end
      total = cumulative.last.to_f64
      family.add("#{@name}_bucket", total, labels + [{"le", "+Inf"}])
      family.add("#{@name}_sum", child.sum, labels)
      family.add("#{@name}_count", total, labels)
      family.add_created("#{@name}_created", child.created, labels)
    end
  end
end
