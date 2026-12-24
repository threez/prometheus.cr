require "../../spec_helper"

describe Prometheus::Gauge do
  it "sets, increments and decrements" do
    g = Prometheus::Gauge.new("g", "g")
    g.set(5)
    g.inc
    g.inc(2.5)
    g.dec
    g.dec(0.5)
    g.value.should eq 7.0
  end

  it "sets the current time" do
    g = Prometheus::Gauge.new("g", "g")
    g.set_to_current_time
    (g.value - Time.utc.to_unix_ms / 1000.0).abs.should be < 5
  end

  it "tracks in-progress work even when the block raises" do
    g = Prometheus::Gauge.new("g", "g")
    g.track_inprogress { g.value.should eq 1.0 }.should eq 1.0
    expect_raises(Exception, "boom") { g.track_inprogress { raise "boom" } }
    g.value.should eq 0.0
  end

  it "times a block" do
    g = Prometheus::Gauge.new("g", "g")
    g.time { sleep 5.milliseconds }
    g.value.should be > 0.004
  end

  it "supports labels" do
    g = Prometheus::Gauge.new("g", "g", ["k"])
    g.labels("a").set(1)
    sample_value(g.collect, "g", [{"k", "a"}]).should eq 1.0
  end

  it "is exact under concurrent updates" do
    g = Prometheus::Gauge.new("g", "g")
    done = Channel(Nil).new
    8.times do
      spawn do
        1_000.times { g.inc }
        400.times { g.dec }
        done.send nil
      end
    end
    8.times { done.receive }
    g.value.should eq 8 * 600
  end
end

describe Prometheus::Untyped do
  it "exposes an untyped value" do
    u = Prometheus::Untyped.new("legacy", "l")
    u.set(4)
    u.value.should eq 4.0
    u.collect.first.type.should eq Prometheus::MetricType::Untyped
  end
end
