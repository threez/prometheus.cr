require "spec"
require "../src/prometheus"
require "../src/prometheus/runtime"
require "../src/prometheus/process"

# Finds the first sample with the given name and labels in gathered families.
def sample_value(families : Array(Prometheus::MetricFamily), name : String, labels : Prometheus::LabelPairs = Prometheus::LabelPairs.new) : Float64?
  families.each do |family|
    family.samples.each do |sample|
      return sample.value if sample.name == name && sample.labels == labels
    end
  end
  nil
end

# Like `sample_value` but fails when the sample does not exist.
def sample_value!(families : Array(Prometheus::MetricFamily), name : String, labels : Prometheus::LabelPairs = Prometheus::LabelPairs.new) : Float64
  sample_value(families, name, labels) || raise "sample #{name}#{labels} not found"
end
