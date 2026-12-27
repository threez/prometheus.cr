require "../../spec_helper"

private def families
  r = Prometheus::Registry.new
  c = r.counter("req", "Requests \"served\"\nsecond line", ["path"])
  c.labels("a\"b\\c\nd").inc(2)
  r.gauge("temp", "Temperature").set(-1.5)
  r.info("build", "Build", {"v" => "1"})
  r.state_set("mode", "Mode", ["on", "off"]).only("on")
  r.untyped("legacy", "").set(Float64::INFINITY)
  r.gather
end

describe Prometheus::Encoder::Text do
  it "encodes the 0.0.4 text format" do
    Prometheus::Encoder::Text.encode(families).should eq <<-'TEXT'
      # HELP build_info Build
      # TYPE build_info gauge
      build_info{v="1"} 1
      # TYPE legacy untyped
      legacy +Inf
      # HELP mode Mode
      # TYPE mode gauge
      mode{mode="on"} 1
      mode{mode="off"} 0
      # HELP req_total Requests "served"\nsecond line
      # TYPE req_total counter
      req_total{path="a\"b\\c\nd"} 2
      # HELP temp Temperature
      # TYPE temp gauge
      temp -1.5

      TEXT
  end

  it "writes timestamps in milliseconds" do
    f = Prometheus::MetricFamily.new("x", "", Prometheus::MetricType::Gauge).add("x", 1.0, timestamp: 1_500_i64)
    Prometheus::Encoder::Text.encode([f]).should eq "# TYPE x gauge\nx 1 1500\n"
  end

  it "writes to an IO" do
    io = IO::Memory.new
    Prometheus::Encoder::Text.encode(families, io)
    io.to_s.should contain "temp -1.5"
  end
end

describe Prometheus::Encoder::OpenMetrics do
  it "encodes OpenMetrics with native types and EOF" do
    Prometheus::Encoder::OpenMetrics.encode(families.tap(&.each(&.created.clear))).should eq <<-'TEXT'
      # TYPE build info
      # HELP build Build
      build_info{v="1"} 1
      # TYPE legacy unknown
      legacy +Inf
      # TYPE mode stateset
      # HELP mode Mode
      mode{mode="on"} 1
      mode{mode="off"} 0
      # TYPE req counter
      # HELP req Requests \"served\"\nsecond line
      req_total{path="a\"b\\c\nd"} 2
      # TYPE temp gauge
      # HELP temp Temperature
      temp -1.5
      # EOF

      TEXT
  end

  it "writes timestamps in seconds" do
    f = Prometheus::MetricFamily.new("x", "", Prometheus::MetricType::Gauge).add("x", 1.0, timestamp: 1_005_i64)
    Prometheus::Encoder::OpenMetrics.encode([f], IO::Memory.new)
    Prometheus::Encoder::OpenMetrics.encode([f]).should eq "# TYPE x gauge\nx 1 1.005\n# EOF\n"
  end

  it "writes timestamps before the epoch" do
    f = Prometheus::MetricFamily.new("x", "", Prometheus::MetricType::Gauge)
    f.add("x", 1.0, timestamp: -1_i64).add("x", 1.0, timestamp: -1_500_i64)
    Prometheus::Encoder::OpenMetrics.encode([f]).should eq "# TYPE x gauge\nx 1 -0.001\nx 1 -1.500\n# EOF\n"
  end

  it "does not interleave the samples of different label sets" do
    registry = Prometheus::Registry.new({"env" => "test"})
    counter = registry.counter("c", "", ["k"])
    histogram = registry.histogram("h", "", ["k"], buckets: [1.0])
    summary = registry.summary("s", "", ["k"], quantiles: [0.5])
    {"a", "b"}.each do |value|
      counter.labels(value).inc
      histogram.labels(value).observe(0.5)
      summary.labels(value).observe(0.5)
    end
    lines = Prometheus::Encoder::OpenMetrics.encode(registry.gather).lines.reject(&.starts_with?('#'))
    lines.map { |line| "#{line[0]} #{line[/k="(.)"/, 1]}" }.chunks(&.itself).map(&.first).should eq [
      "c a", "c b", "h a", "h b", "s a", "s b",
    ]
    lines.count(&.includes?("_created{")).should eq 6
  end

  it "exposes the content types" do
    Prometheus::Encoder::Text::CONTENT_TYPE.should start_with "text/plain; version=0.0.4"
    Prometheus::Encoder::OpenMetrics::CONTENT_TYPE.should start_with "application/openmetrics-text"
  end
end
