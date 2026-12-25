module Prometheus
  # The kind of a metric family.
  #
  # `Info` and `StateSet` are OpenMetrics types; the classic text format
  # represents them as `gauge`.
  enum MetricType
    Counter
    Gauge
    Histogram
    Summary
    Untyped
    Info
    StateSet

    # Type keyword used by the Prometheus text format 0.0.4.
    def text_name : String
      case self
      in Counter   then "counter"
      in Gauge     then "gauge"
      in Histogram then "histogram"
      in Summary   then "summary"
      in Untyped   then "untyped"
      in Info      then "gauge"
      in StateSet  then "gauge"
      end
    end

    # Type keyword used by OpenMetrics 1.0.
    def openmetrics_name : String
      case self
      in Counter   then "counter"
      in Gauge     then "gauge"
      in Histogram then "histogram"
      in Summary   then "summary"
      in Untyped   then "unknown"
      in Info      then "info"
      in StateSet  then "stateset"
      end
    end
  end

  # Ordered label name/value pairs of one sample.
  alias LabelPairs = Array(Tuple(String, String))

  # One time series value, e.g. `http_requests_total{code="200"} 12`.
  struct Sample
    getter name : String
    getter labels : LabelPairs
    getter value : Float64
    # Optional timestamp in milliseconds since the epoch.
    getter timestamp : Int64?

    def initialize(@name, @value, @labels = LabelPairs.new, @timestamp = nil)
    end
  end

  # A named group of samples sharing one type and help text. This is the
  # exchange format between metrics, encoders, the parser and push clients.
  class MetricFamily
    getter name : String
    property help : String
    getter type : MetricType
    getter samples : Array(Sample)
    # OpenMetrics unit (`# UNIT`), e.g. `seconds`. Ignored by the text format.
    property unit : String?
    # `<name>_created` samples (creation time in seconds), OpenMetrics only.
    getter created : Array(Sample) = [] of Sample

    def initialize(@name, @help, @type, @samples = [] of Sample, @unit = nil)
    end

    # Adds a creation timestamp series, e.g. `http_requests_created`.
    def add_created(name : String, seconds : Float64, labels : LabelPairs = LabelPairs.new) : self
      @created << Sample.new(name, seconds, labels)
      self
    end

    def add(name : String, value : Float64, labels : LabelPairs = LabelPairs.new, timestamp : Int64? = nil) : self
      @samples << Sample.new(name, value, labels, timestamp)
      self
    end
  end
end
