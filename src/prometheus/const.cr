module Prometheus
  # Builders for metric families that are computed at scrape time, for values
  # you cannot (or do not want to) keep in a metric object, such as a queue
  # length or a counter owned by another library.
  #
  # ```
  # registry.collect("app_queue_depth", "app_jobs_processed_total") do |sink|
  #   sink.gauge("app_queue_depth", "Jobs waiting.", queue.size)
  #   sink.counter("app_jobs_processed_total", "Jobs done.", done, {"queue" => "default"})
  # end
  # ```
  module Const
    def self.gauge(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : MetricFamily
      single(name, help, MetricType::Gauge, value, labels)
    end

    # `name` is normalized to end in `_total`.
    def self.counter(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : MetricFamily
      single(name.ends_with?("_total") ? name : "#{name}_total", help, MetricType::Counter, value, labels)
    end

    def self.untyped(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : MetricFamily
      single(name, help, MetricType::Untyped, value, labels)
    end

    private def self.single(name : String, help : String, type : MetricType, value : Number, labels : Hash(String, String)) : MetricFamily
      Names.validate_metric_name!(name)
      pairs = labels.map { |label, text| {Names.validate_label_name!(label), text} }
      MetricFamily.new(name, help, type).add(name, value.to_f64, pairs)
    end

    # Collects families emitted by a `FuncCollector` block. Only the names the
    # collector declared may be emitted, so duplicate detection stays sound.
    class Sink
      getter families = [] of MetricFamily

      def initialize(@allowed : Set(String))
      end

      def gauge(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : self
        add(Const.gauge(name, help, value, labels))
      end

      def counter(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : self
        add(Const.counter(name, help, value, labels))
      end

      def untyped(name : String, help : String, value : Number, labels : Hash(String, String) = {} of String => String) : self
        add(Const.untyped(name, help, value, labels))
      end

      # Adds a prebuilt family, e.g. one with several samples.
      def add(family : MetricFamily) : self
        raise ArgumentError.new("family #{family.name.inspect} was not declared by the collector") unless @allowed.includes?(family.name)
        @families << family
        self
      end
    end
  end

  # A collector backed by a block, evaluated at scrape time.
  class FuncCollector
    include Collector

    getter family_names : Array(String)

    def initialize(@family_names : Array(String), &@block : Const::Sink ->)
      @family_names.each { |name| Names.validate_metric_name!(name) }
      raise ArgumentError.new("declare at least one family name") if @family_names.empty?
    end

    def collect : Array(MetricFamily)
      sink = Const::Sink.new(@family_names.to_set)
      @block.call(sink)
      sink.families
    end
  end
end
