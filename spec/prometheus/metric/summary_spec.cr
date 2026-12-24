require "../../spec_helper"

describe Prometheus::Summary do
  it "computes quantiles, sum and count" do
    s = Prometheus::Summary.new("s", "s", quantiles: [0.5, 1.0])
    (1..10).each { |i| s.observe(i) }
    families = s.collect
    sample_value(families, "s", [{"quantile", "0.5"}]).should eq 5.0
    sample_value(families, "s", [{"quantile", "1"}]).should eq 10.0
    sample_value(families, "s_sum").should eq 55.0
    sample_value(families, "s_count").should eq 10.0
  end

  it "reports NaN quantiles without observations" do
    s = Prometheus::Summary.new("s", "s", quantiles: [0.5])
    sample_value!(s.collect, "s", [{"quantile", "0.5"}]).nan?.should be_true
  end

  it "slides over the most recent observations" do
    s = Prometheus::Summary.new("s", "s", quantiles: [0.0], window: 3)
    (1..10).each { |i| s.observe(i) }
    sample_value(s.collect, "s", [{"quantile", "0"}]).should eq 8.0
    sample_value(s.collect, "s_count").should eq 10.0
  end

  it "validates arguments" do
    expect_raises(ArgumentError) { Prometheus::Summary.new("s", "s", quantiles: [1.5]) }
    expect_raises(ArgumentError) { Prometheus::Summary.new("s", "s", window: 0) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Summary.new("s", "s", ["quantile"]) }
  end

  it "times a block" do
    s = Prometheus::Summary.new("s", "s")
    s.time { sleep 1.millisecond }
    sample_value(s.collect, "s_count").should eq 1.0
  end

  it "supports labels" do
    s = Prometheus::Summary.new("s", "s", ["k"], quantiles: [0.5])
    s.labels("a").observe(3)
    sample_value(s.collect, "s", [{"k", "a"}, {"quantile", "0.5"}]).should eq 3.0
  end
end
