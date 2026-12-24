module Prometheus
  # Constant metadata exposed as labels on a gauge with value 1, e.g. build
  # information. The name is normalized to end in `_info`.
  class Info
    include Collector

    getter name : String
    getter help : String

    def initialize(name : String, @help : String, labels : Hash(String, String) = {} of String => String)
      @name = Names.validate_metric_name!(name.ends_with?("_info") ? name : "#{name}_info")
      @labels = LabelPairs.new
      @mutex = Mutex.new
      self.labels = labels
    end

    # Replaces the exposed labels.
    def labels=(labels : Hash(String, String)) : Nil
      pairs = labels.map { |k, v| {Names.validate_label_name!(k), v} }
      @mutex.synchronize { @labels = pairs }
    end

    def family_names : Array(String)
      [@name]
    end

    def collect : Array(MetricFamily)
      pairs = @mutex.synchronize { @labels.dup }
      [MetricFamily.new(@name, @help, MetricType::Info).add(@name, 1.0, pairs)]
    end
  end
end
