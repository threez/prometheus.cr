require "../../spec_helper"

describe Prometheus::Counter do
  it "appends _total to the name" do
    Prometheus::Counter.new("requests", "r").name.should eq "requests_total"
    Prometheus::Counter.new("requests_total", "r").name.should eq "requests_total"
  end

  it "counts ints and floats" do
    c = Prometheus::Counter.new("c", "c")
    c.inc
    c.inc(2)
    c.inc(0.5)
    c.value.should eq 3.5
  end

  it "refuses to decrease" do
    c = Prometheus::Counter.new("c", "c")
    expect_raises(ArgumentError) { c.inc(-1) }
    expect_raises(ArgumentError) { c.inc(-0.1) }
    expect_raises(ArgumentError) { c.inc(Float64::NAN) }
  end

  it "keeps labelled children apart" do
    c = Prometheus::Counter.new("c", "c", ["code"])
    c.labels("200").inc
    c.labels("200").inc
    c.labels("500").inc
    c.size.should eq 2
    samples = c.collect.first.samples
    samples.map { |sample| {sample.labels, sample.value} }.should eq [
      {[{"code", "200"}], 2.0},
      {[{"code", "500"}], 1.0},
    ]
  end

  it "validates the number of label values" do
    c = Prometheus::Counter.new("c", "c", ["a", "b"])
    expect_raises(ArgumentError) { c.labels("x") }
  end

  it "rejects invalid and duplicate label names" do
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Counter.new("c", "c", ["__x"]) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Counter.new("c", "c", ["a", "a"]) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Counter.new("bad name", "c") }
  end

  it "removes and clears series" do
    c = Prometheus::Counter.new("c", "c", ["a"])
    c.labels("x").inc
    c.remove("x").should be_true
    c.remove("x").should be_false
    c.labels("y")
    c.clear
    c.size.should eq 0
  end

  it "caps cardinality and reports dropped series" do
    c = Prometheus::Counter.new("c", "c", ["id"], max_series: 2)
    5.times { |i| c.labels(i.to_s).inc }
    c.size.should eq 2
    c.dropped_series.should eq 3
    c.collect.first.samples.size.should eq 2
  end

  it "is exact under concurrent increments" do
    c = Prometheus::Counter.new("c", "c")
    done = Channel(Nil).new
    8.times do
      spawn do
        5_000.times { c.inc }
        5_000.times { c.inc(0.5) }
        done.send nil
      end
    end
    8.times { done.receive }
    c.value.should eq 8 * (5_000 + 2_500)
  end
end
