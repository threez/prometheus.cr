require "../../spec_helper"

describe Prometheus::Histogram do
  it "fills cumulative buckets, sum and count" do
    h = Prometheus::Histogram.new("h", "h", buckets: [1.0, 5.0])
    [0.5, 1.0, 3.0, 7.0].each { |v| h.observe(v) }
    families = h.collect
    sample_value(families, "h_bucket", [{"le", "1"}]).should eq 2.0
    sample_value(families, "h_bucket", [{"le", "5"}]).should eq 3.0
    sample_value(families, "h_bucket", [{"le", "+Inf"}]).should eq 4.0
    sample_value(families, "h_sum").should eq 11.5
    sample_value(families, "h_count").should eq 4.0
  end

  it "keeps labels before le" do
    h = Prometheus::Histogram.new("h", "h", ["m"], buckets: [1.0])
    h.labels("GET").observe(2)
    h.collect.first.samples.first.labels.should eq [{"m", "GET"}, {"le", "1"}]
  end

  it "ignores a trailing +Inf bucket" do
    h = Prometheus::Histogram.new("h", "h", buckets: [1.0, Float64::INFINITY])
    h.buckets.should eq [1.0]
  end

  it "rejects invalid buckets and the reserved le label" do
    expect_raises(ArgumentError) { Prometheus::Histogram.new("h", "h", buckets: [] of Float64) }
    expect_raises(ArgumentError) { Prometheus::Histogram.new("h", "h", buckets: [2.0, 1.0]) }
    expect_raises(ArgumentError) { Prometheus::Histogram.new("h", "h", buckets: [1.0, 1.0]) }
    expect_raises(ArgumentError) { Prometheus::Histogram.new("h", "h", buckets: [Float64::NAN]) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Histogram.new("h", "h", ["le"]) }
  end

  it "generates linear and exponential buckets" do
    Prometheus::Histogram.linear_buckets(1.0, 2.0, 3).should eq [1.0, 3.0, 5.0]
    Prometheus::Histogram.exponential_buckets(1.0, 2.0, 4).should eq [1.0, 2.0, 4.0, 8.0]
    expect_raises(ArgumentError) { Prometheus::Histogram.linear_buckets(1.0, 1.0, 0) }
    expect_raises(ArgumentError) { Prometheus::Histogram.exponential_buckets(0.0, 2.0, 1) }
    expect_raises(ArgumentError) { Prometheus::Histogram.exponential_buckets(1.0, 1.0, 1) }
    expect_raises(ArgumentError) { Prometheus::Histogram.exponential_buckets(1.0, 2.0, 0) }
  end

  it "times a block" do
    h = Prometheus::Histogram.new("h", "h")
    h.time { sleep 2.milliseconds }
    sample_value(h.collect, "h_count").should eq 1.0
    sample_value!(h.collect, "h_sum").should be > 0.001
  end

  it "counts NaN into +Inf" do
    h = Prometheus::Histogram.new("h", "h", buckets: [1.0])
    h.observe(Float64::NAN)
    sample_value(h.collect, "h_bucket", [{"le", "1"}]).should eq 0.0
    sample_value(h.collect, "h_count").should eq 1.0
  end

  it "is exact under concurrent observations" do
    h = Prometheus::Histogram.new("h", "h", buckets: [1.0, 2.0])
    done = Channel(Nil).new
    8.times do
      spawn do
        1_000.times { |i| h.observe(i % 3) }
        done.send nil
      end
    end
    8.times { done.receive }
    families = h.collect
    sample_value(families, "h_count").should eq 8000.0
    sample_value(families, "h_sum").should eq 8 * 999.0
    sample_value(families, "h_bucket", [{"le", "+Inf"}]).should eq 8000.0
  end
end
