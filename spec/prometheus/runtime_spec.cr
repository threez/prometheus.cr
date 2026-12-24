require "../spec_helper"

describe Prometheus::RuntimeCollector do
  it "reports GC, fiber and build metrics" do
    registry = Prometheus::Registry.new
    Prometheus.register_runtime(registry)
    families = registry.gather
    sample_value!(families, "crystal_gc_heap_bytes").should be > 0
    sample_value!(families, "crystal_gc_allocated_bytes_total").should be > 0
    sample_value!(families, "crystal_fibers").should be >= 1
    sample_value(families, "crystal_gc_collections_total").should_not be_nil
    ["free_bytes", "unmapped_bytes", "bytes_since_gc", "non_gc_bytes"].each do |suffix|
      sample_value(families, "crystal_gc_#{suffix}").should_not be_nil
    end
    info = families.find! { |family| family.name == "crystal_info" }
    info.samples.first.labels.to_h["version"].should eq Crystal::VERSION
  end

  it "sees new fibers" do
    registry = Prometheus::Registry.new
    registry.register Prometheus::RuntimeCollector.new
    before = sample_value!(registry.gather, "crystal_fibers")
    done = Channel(Nil).new
    5.times { spawn { done.receive } }
    Fiber.yield
    sample_value!(registry.gather, "crystal_fibers").should be >= before + 5
    5.times { done.send nil }
  end

  it "declares all emitted family names" do
    collector = Prometheus::RuntimeCollector.new
    collector.collect.map(&.name).sort!.should eq collector.family_names.sort
  end
end
