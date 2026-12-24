require "../spec_helper"

describe Prometheus::Registry do
  it "creates and registers all metric types" do
    r = Prometheus::Registry.new
    r.counter("c", "c").inc
    r.gauge("g", "g").set(1)
    r.untyped("u", "u").set(1)
    r.histogram("h", "h").observe(1)
    r.summary("s", "s").observe(1)
    r.info("i", "i", {"a" => "b"})
    r.state_set("st", "st", ["x"])
    r.gather.map(&.name).should eq ["c_total", "g", "h", "i_info", "s", "st", "u"]
  end

  it "rejects duplicate names" do
    r = Prometheus::Registry.new
    r.counter("c", "c")
    expect_raises(Prometheus::DuplicateError, /c_total/) { r.counter("c_total", "again") }
  end

  it "unregisters collectors" do
    r = Prometheus::Registry.new
    c = r.gauge("g", "g")
    r.unregister(c).should be_true
    r.unregister(c).should be_false
    r.gather.should be_empty
    r.gauge("g", "g")
  end

  it "reports dropped series" do
    r = Prometheus::Registry.new
    c = r.counter("c", "c", ["id"], max_series: 1)
    c.labels("a").inc
    c.labels("b").inc
    sample_value(r.gather, "prometheus_dropped_series_total", [{"metric", "c_total"}]).should eq 1.0
  end

  it "provides a default registry" do
    Prometheus.default.should be Prometheus::Registry.default
  end
end
