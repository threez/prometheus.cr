module Prometheus
  # Base class of all labelled metrics. `C` is the child type holding the
  # actual values for one label combination.
  #
  # Hot path: keep the child returned by `#labels` and call it directly; that
  # is a single atomic operation without any lookup or allocation. Looking up
  # a child takes a mutex.
  abstract class Metric(C)
    include Collector

    DEFAULT_MAX_SERIES = 10_000

    getter name : String
    getter help : String
    getter label_names : Array(String)
    # Upper bound of distinct label combinations. Further combinations are
    # not recorded (see `#dropped_series`) instead of growing without limit.
    getter max_series : Int32
    # OpenMetrics unit; the family name must end in `_<unit>`.
    getter unit : String?
    # Labels with a fixed value attached to every series of this metric.
    getter const_labels : Hash(String, String)

    @children = {} of Array(String) => C
    @mutex = Mutex.new
    @dropped = Atomic(Int64).new(0)
    @overflow : C?
    @default : C?
    @const_pairs : LabelPairs

    def initialize(name : String, @help : String, label_names : Array(String) = [] of String, @max_series : Int32 = DEFAULT_MAX_SERIES,
                   *, @unit : String? = nil, const_labels : Hash(String, String) = {} of String => String)
      @name = Names.validate_metric_name!(normalize_name(name))
      @label_names = label_names.map { |label| Names.validate_label_name!(label) }
      raise InvalidNameError.new("duplicate label names in #{@label_names}") if @label_names.uniq.size != @label_names.size
      reserved_label_names.each do |reserved|
        raise InvalidNameError.new("label name #{reserved.inspect} is reserved for #{self.class}") if @label_names.includes?(reserved)
      end
      @const_labels = const_labels.dup
      @const_pairs = Names.validate_const_labels!(@const_labels, @label_names + reserved_label_names)
      @unit.try { |unit| Names.validate_unit!(unit, unit_base_name) }
      ensure_default
    end

    # Child for the given label values (created on first use).
    # Raises `ArgumentError` when the number of values does not match.
    def labels(*values : String) : C
      labels(values.to_a)
    end

    def labels(values : Array(String)) : C
      unless values.size == @label_names.size
        raise ArgumentError.new("#{@name}: expected #{@label_names.size} label values, got #{values.size}")
      end
      @mutex.synchronize do
        if child = @children[values]?
          return child
        end
        if @children.size >= @max_series
          @dropped.add(1, :relaxed)
          return (@overflow ||= new_child)
        end
        child = new_child
        @children[values.dup] = child
        child
      end
    end

    # Removes the series for the given label values.
    def remove(*values : String) : Bool
      @mutex.synchronize { !@children.delete(values.to_a).nil? }
    end

    # Removes all series.
    def clear : Nil
      @mutex.synchronize do
        @children.clear
        @default = nil
        ensure_default_unlocked
      end
    end

    # Number of series currently held.
    def size : Int32
      @mutex.synchronize { @children.size }
    end

    def dropped_series : Int64
      @dropped.get(:relaxed)
    end

    def family_names : Array(String)
      [@name]
    end

    def collect : Array(MetricFamily)
      family = MetricFamily.new(@name, @help, metric_type, unit: @unit)
      entries = @mutex.synchronize { @children.to_a }
      entries.each do |values, child|
        collect_child(family, @label_names.zip(values) + @const_pairs, child)
      end
      [family]
    end

    # The child of an unlabelled metric.
    protected def default : C
      @default || @mutex.synchronize { ensure_default_unlocked } || raise(Error.new("#{@name} has labels, use #labels(...) to select a series"))
    end

    # Unlabelled metrics expose their zero value before the first update.
    private def ensure_default
      @mutex.synchronize { ensure_default_unlocked }
    end

    private def ensure_default_unlocked : C?
      return unless @label_names.empty?
      @default ||= (@children[[] of String]? || (@children[[] of String] = new_child))
    end

    # Name the unit suffix is checked against (families like counters drop `_total`).
    protected def unit_base_name : String
      @name
    end

    # Hook to adjust the name (e.g. append `_total`) before validation.
    protected def normalize_name(name : String) : String
      name
    end

    # Label names that users may not declare (e.g. `le` on histograms).
    protected def reserved_label_names : Array(String)
      [] of String
    end

    protected abstract def new_child : C
    protected abstract def metric_type : MetricType
    protected abstract def collect_child(family : MetricFamily, labels : LabelPairs, child : C) : Nil
  end
end
