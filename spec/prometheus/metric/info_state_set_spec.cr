require "../../spec_helper"

describe Prometheus::Info do
  it "exposes labels on a gauge of value 1" do
    info = Prometheus::Info.new("build", "Build", {"version" => "1.2"})
    info.name.should eq "build_info"
    family = info.collect.first
    family.type.should eq Prometheus::MetricType::Info
    family.samples.first.labels.should eq [{"version", "1.2"}]
    family.samples.first.value.should eq 1.0
  end

  it "replaces labels" do
    info = Prometheus::Info.new("build_info", "Build")
    info.labels = {"a" => "b"}
    info.collect.first.samples.first.labels.should eq [{"a", "b"}]
    expect_raises(Prometheus::InvalidNameError) { info.labels = {"__a" => "b"} }
  end
end

describe Prometheus::StateSet do
  it "exposes one series per state" do
    s = Prometheus::StateSet.new("mode", "Mode", ["a", "b"])
    s.set("a")
    s.set("b", false)
    sample_value(s.collect, "mode", [{"mode", "a"}]).should eq 1.0
    sample_value(s.collect, "mode", [{"mode", "b"}]).should eq 0.0
  end

  it "supports exclusive states" do
    s = Prometheus::StateSet.new("mode", "Mode", ["a", "b"])
    s.set("a")
    s.only("b")
    sample_value(s.collect, "mode", [{"mode", "a"}]).should eq 0.0
    sample_value(s.collect, "mode", [{"mode", "b"}]).should eq 1.0
  end

  it "validates states" do
    expect_raises(ArgumentError) { Prometheus::StateSet.new("m", "m", [] of String) }
    expect_raises(ArgumentError) { Prometheus::StateSet.new("m", "m", ["a", "a"]) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::StateSet.new("app:mode", "m", ["a"]) }
    s = Prometheus::StateSet.new("m", "m", ["a"])
    expect_raises(ArgumentError) { s.set("x") }
    expect_raises(ArgumentError) { s.only("x") }
    s.family_names.should eq ["m"]
  end
end
