require "../spec_helper"

describe "constant labels" do
  it "adds registry labels to every series, keeping a series' own value on collision" do
    registry = Prometheus::Registry.new({"env" => "prod", "region" => "eu"})
    registry.counter("jobs", "Jobs", ["region"]).labels("us").inc
    registry.gauge("up_info_like", "Gauge").set(1)
    families = registry.gather
    sample_value!(families, "jobs_total", [{"region", "us"}, {"env", "prod"}]).should eq 1.0
    sample_value!(families, "up_info_like", [{"env", "prod"}, {"region", "eu"}]).should eq 1.0
  end

  it "adds per-metric labels, including to histogram buckets" do
    registry = Prometheus::Registry.new
    histogram = registry.histogram("lat", "Latency", buckets: [1.0], const_labels: {"service" => "api"})
    histogram.observe(0.5)
    sample_value!(registry.gather, "lat_bucket", [{"service", "api"}, {"le", "1"}]).should eq 1.0
    sample_value!(registry.gather, "lat_count", [{"service", "api"}]).should eq 1.0
  end

  it "rejects invalid names and collisions" do
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Registry.new({"9bad" => "x"}) }
    expect_raises(Prometheus::InvalidNameError, /collides/) { Prometheus::Counter.new("c", "h", ["a"], const_labels: {"a" => "x"}) }
    expect_raises(Prometheus::InvalidNameError, /collides/) { Prometheus::Histogram.new("h", "h", const_labels: {"le" => "x"}) }
  end

  it "does not mutate cached families from custom collectors" do
    registry = Prometheus::Registry.new({"env" => "prod"})
    cached = Prometheus::MetricFamily.new("cached", "", Prometheus::MetricType::Gauge).add("cached", 1.0)
    registry.register(Prometheus::FuncCollector.new(["cached"], &.add(cached)))
    2.times { registry.gather }
    cached.samples.first.labels.should be_empty
    sample_value!(registry.gather, "cached", [{"env", "prod"}]).should eq 1.0
  end
end

describe "units" do
  it "writes # UNIT in OpenMetrics and ignores it in the text format" do
    registry = Prometheus::Registry.new
    registry.gauge("temp_celsius", "Temperature", unit: "celsius").set(21.5)
    registry.counter("sent_bytes", "Sent", unit: "bytes").inc
    families = registry.gather
    openmetrics = Prometheus::Encoder::OpenMetrics.encode(families)
    openmetrics.should contain "# TYPE temp_celsius gauge\n# UNIT temp_celsius celsius\n# HELP temp_celsius Temperature\n"
    openmetrics.should contain "# UNIT sent_bytes bytes\n"
    Prometheus::Encoder::Text.encode(families).should_not contain "UNIT"
  end

  it "requires the family name to end in the unit" do
    expect_raises(Prometheus::InvalidNameError, /must end with its unit/) { Prometheus::Gauge.new("temp", "h", unit: "celsius") }
    expect_raises(Prometheus::InvalidNameError, /invalid unit/) { Prometheus::Gauge.new("temp_c", "h", unit: "c e") }
    Prometheus::Counter.new("sent_bytes_total", "h", unit: "bytes").unit.should eq "bytes"
  end

  it "is read by the parser" do
    text = "# TYPE temp_celsius gauge\n# UNIT temp_celsius celsius\n# HELP temp_celsius T\ntemp_celsius 1\n# EOF\n"
    Prometheus::Parser.new(openmetrics: true).parse(text).first.unit.should eq "celsius"
  end
end

describe "_created" do
  it "is emitted by OpenMetrics for counters, histograms and summaries but not by the text format" do
    registry = Prometheus::Registry.new
    registry.counter("c", "C").inc
    registry.histogram("h", "H", buckets: [1.0]).observe(0.5)
    registry.summary("s", "S").observe(1.0)
    registry.gauge("g", "G").set(1)
    families = registry.gather
    openmetrics = Prometheus::Encoder::OpenMetrics.encode(families)
    {"c_created", "h_created", "s_created"}.each { |name| openmetrics.should match(/^#{name} \d+(\.\d+)?$/m) }
    openmetrics.should_not contain "g_created"
    Prometheus::Encoder::Text.encode(families).should_not contain "_created"
  end

  it "round-trips through the parser" do
    registry = Prometheus::Registry.new
    registry.counter("c", "C", ["k"]).labels("v").inc
    parsed = Prometheus::Parser.new(openmetrics: true).parse(Prometheus::Encoder::OpenMetrics.encode(registry.gather))
    family = parsed.first
    family.samples.map(&.name).should eq ["c_total"]
    family.created.size.should eq 1
    family.created.first.name.should eq "c_created"
    family.created.first.labels.should eq [{"k", "v"}]
    family.created.first.value.should be > 1.7e9
  end
end

describe Prometheus::Const do
  it "builds single-sample families" do
    gauge = Prometheus::Const.gauge("queue_depth", "Depth", 3, {"queue" => "a"})
    gauge.type.should eq Prometheus::MetricType::Gauge
    gauge.samples.first.labels.should eq [{"queue", "a"}]
    Prometheus::Const.counter("jobs", "Jobs", 2).name.should eq "jobs_total"
    Prometheus::Const.untyped("u", "", 1.5).type.should eq Prometheus::MetricType::Untyped
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Const.gauge("9bad", "", 1) }
  end
end

describe Prometheus::FuncCollector do
  it "evaluates the block at every scrape" do
    registry = Prometheus::Registry.new
    depth = 1
    registry.collect("app_queue_depth", "app_done_total") do |sink|
      sink.gauge("app_queue_depth", "Depth", depth)
      sink.counter("app_done_total", "Done", depth * 10)
    end
    sample_value!(registry.gather, "app_queue_depth").should eq 1.0
    depth = 4
    sample_value!(registry.gather, "app_queue_depth").should eq 4.0
    sample_value!(registry.gather, "app_done_total").should eq 40.0
  end

  it "rejects undeclared families and duplicate registration" do
    registry = Prometheus::Registry.new
    registry.collect("declared", &.gauge("other", "", 1))
    expect_raises(ArgumentError, /not declared/) { registry.gather }
    registry.counter("taken", "t")
    expect_raises(Prometheus::DuplicateError) { registry.collect("taken_total") { |_| } }
    expect_raises(ArgumentError) { Prometheus::FuncCollector.new([] of String) { |_| } }
  end
end
