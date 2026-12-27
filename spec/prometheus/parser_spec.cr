require "../spec_helper"

private def parse(text : String, **options)
  Prometheus::Parser.new(**options).parse(text)
end

# Flattens families into comparable `{name, labels, value-string, timestamp}`.
private def flatten(families : Array(Prometheus::MetricFamily))
  families.flat_map do |family|
    family.samples.map { |sample| {sample.name, sample.labels, Prometheus::Names.format_value(sample.value), sample.timestamp} }
  end.sort_by! { |row| {row[0], row[1].to_s} }
end

describe Prometheus::Parser do
  it "parses counters, help and timestamps" do
    families = parse("# HELP a_total A \\\"b\\\"\\nline\n# TYPE a_total counter\na_total{x=\"1\"} 3 123\n")
    families.size.should eq 1
    family = families.first
    family.type.should eq Prometheus::MetricType::Counter
    family.help.should eq "A \\\"b\\\"\nline"
    family.samples.first.labels.should eq [{"x", "1"}]
    family.samples.first.timestamp.should eq 123
  end

  it "groups histogram and summary series" do
    families = parse(<<-TEXT)
      # TYPE h histogram
      h_bucket{le="1"} 2
      h_bucket{le="+Inf"} 3
      h_sum 4.5
      h_count 3
      # TYPE s summary
      s{quantile="0.5"} 1
      s_sum 2
      s_count 3
      TEXT
    families.map(&.name).should eq ["h", "s"]
    families[0].samples.size.should eq 4
    families[1].samples.size.should eq 3
  end

  it "keeps counters without a _total suffix in the text format" do
    families = parse("# HELP hits Hits\n# TYPE hits counter\nhits 3\n")
    families.map { |family| {family.name, family.type, family.help} }.should eq [
      {"hits", Prometheus::MetricType::Counter, "Hits"},
    ]
    families.first.samples.map(&.value).should eq [3.0]
  end

  it "treats undeclared series as untyped" do
    families = parse("# HELP plain Plain\nplain 7\n")
    families.first.type.should eq Prometheus::MetricType::Untyped
    families.first.help.should eq "Plain"
  end

  it "parses special values and label escapes" do
    families = parse("m{a=\"x\\\\y\\nz\\\"\",b=\"\xC3\xA4\"} +Inf\nn NaN\no -Inf\np 1e3\n")
    families[0].samples.first.labels.should eq [{"a", "x\\y\nz\""}, {"b", "ä"}]
    families[0].samples.first.value.should eq Float64::INFINITY
    families[1].samples.first.value.nan?.should be_true
    families[2].samples.first.value.should eq -Float64::INFINITY
    families[3].samples.first.value.should eq 1000.0
  end

  it "allows spaces, trailing commas and CRLF" do
    families = parse("m{ a = \"1\" , } 5\r\n\r\n")
    families.first.samples.first.labels.should eq [{"a", "1"}]
  end

  it "parses OpenMetrics: suffixes, seconds timestamps, exemplars, EOF" do
    text = <<-TEXT
      # TYPE req counter
      # HELP req Requests
      req_total{code="200"} 5 1.5 # {trace_id="abc"} 1 1.0
      req_created{code="200"} 1.0
      # TYPE build info
      build_info{v="1"} 1
      # TYPE h histogram
      h_bucket{le="+Inf"} 1
      h_count 1
      h_sum 2
      h_created 1.0
      # TYPE mode stateset
      mode{mode="a"} 1
      # TYPE u unknown
      u 1
      # EOF
      TEXT
    families = parse(text, openmetrics: true)
    families.map(&.name).should eq ["req_total", "build_info", "h", "mode", "u"]
    families.map(&.type).should eq [
      Prometheus::MetricType::Counter, Prometheus::MetricType::Info, Prometheus::MetricType::Histogram,
      Prometheus::MetricType::StateSet, Prometheus::MetricType::Untyped,
    ]
    families[0].help.should eq "Requests"
    families[0].samples.size.should eq 1
    families[0].samples.first.timestamp.should eq 1500
    families[2].samples.size.should eq 3
  end

  it "unescapes quotes in OpenMetrics HELP" do
    families = parse("# TYPE x gauge\n# HELP x a \\\"b\\\"\nx 1\n# EOF\n", openmetrics: true)
    families.first.help.should eq "a \"b\""
  end

  it "rejects content after EOF in OpenMetrics" do
    expect_raises(Prometheus::ParseError, /after # EOF/) { parse("# EOF\nm 1\n", openmetrics: true) }
  end

  it "reports errors with line numbers" do
    {
      "m{a=1} 1"                       => "expected \"",
      "m{a=\"1\" 1"                    => "expected , or }",
      "m{a=\"1} 1"                     => "unterminated",
      "m{a=\"1\\"                      => "unterminated",
      "m{__x=\"1\"} 1"                 => "invalid label name",
      "m{9=\"1\"} 1"                   => "invalid label name",
      "1m 1"                           => "invalid metric name",
      "m"                              => "missing value",
      "m abc"                          => "invalid value",
      "m 1 abc"                        => "invalid timestamp",
      "m 1 2 3"                        => "trailing content",
      "{} 1"                           => "expected a name",
      "# TYPE m bogus"                 => "unknown metric type",
      "# TYPE 1m counter"              => "invalid metric name",
      "# TYPE m gauge\n# TYPE m gauge" => "second TYPE",
      "m{a=\"1\"}"                     => "missing value",
      "m{a"                            => "expected =",
    }.each do |input, message|
      error = expect_raises(Prometheus::ParseError, /#{Regex.escape(message)}/) { parse(input) }
      error.line.should be >= 1
    end
  end

  it "reports OpenMetrics timestamp errors" do
    expect_raises(Prometheus::ParseError, /timestamp/) { parse("m 1 x\n", openmetrics: true) }
  end

  it "reports OpenMetrics timestamps that do not fit" do
    {"1e300", "-1e300", "nan", "inf"}.each do |timestamp|
      expect_raises(Prometheus::ParseError, /timestamp/) { parse("m 1 #{timestamp}\n", openmetrics: true) }
    end
  end

  it "reports metric names that are not valid UTF-8" do
    expect_raises(Prometheus::ParseError, /invalid metric name/) { parse("# TYPE \xff counter\n") }
  end

  it "assigns interleaved histogram and summary series to their family" do
    families = parse("# TYPE h histogram\n# TYPE s summary\ns_sum 1\nh_count 1\ns_count 1\nh_sum 1\nh_bucket{le=\"+Inf\"} 1\n")
    families.map { |family| {family.name, family.samples.size} }.should eq [{"h", 3}, {"s", 2}]
  end

  it "stays fast with many distinct metric names" do
    text = String.build { |io| 50_000.times { |i| io << "metric_" << i << " 1\nmetric_" << i << "_created 1\n" } }
    start = Time.instant
    parse(text).size.should eq 100_000
    # Took minutes when every sample scanned all families.
    (Time.instant - start).should be < 5.seconds
  end

  it "enforces the line length limit" do
    expect_raises(Prometheus::ParseError, /exceeds 20 bytes/) { parse("m{a=\"#{"x" * 50}\"} 1\n", max_line_bytes: 20) }
  end

  it "enforces the series limit" do
    expect_raises(Prometheus::ParseError, /more than 2 series/) { parse("a 1\nb 1\nc 1\n", max_series: 2) }
  end

  it "keeps unknown comments and escapes in HELP" do
    families = parse("# just a comment\n# HELP m a\\\\b\nm 1\n")
    families.first.help.should eq "a\\b"
  end
end

describe "encode/parse round trip" do
  it "preserves every metric type through the text format" do
    registry = Prometheus::Registry.new
    c = registry.counter("req", "Requests", ["path"])
    c.labels("a\"b\\c\nd").inc(2.5)
    registry.gauge("temp", "Temp").set(-1.5)
    h = registry.histogram("lat", "Latency", ["m"], buckets: [0.1, 1.0])
    [0.05, 0.5, 5.0].each { |v| h.labels("GET").observe(v) }
    s = registry.summary("sz", "Size", quantiles: [0.5, 0.99])
    (1..20).each { |v| s.observe(v) }
    registry.info("build", "Build", {"v" => "1"})
    registry.state_set("mode", "Mode", ["a", "b"]).only("a")
    registry.untyped("legacy", "Legacy").set(Float64::INFINITY)
    Prometheus.register_runtime(registry)
    gathered = registry.gather

    text = Prometheus::Encoder::Text.encode(gathered)
    flatten(Prometheus::Parser.new.parse(text)).should eq flatten(gathered)
  end

  it "preserves every metric type through OpenMetrics" do
    registry = Prometheus::Registry.new
    registry.counter("req", "Requests", ["path"]).labels("x").inc
    registry.histogram("lat", "Latency").observe(0.3)
    registry.info("build", "Build", {"v" => "1"})
    registry.state_set("mode", "Mode", ["a", "b"]).only("b")
    gathered = registry.gather
    text = Prometheus::Encoder::OpenMetrics.encode(gathered)
    parsed = Prometheus::Parser.new(openmetrics: true).parse(text)
    flatten(parsed).should eq flatten(gathered)
    parsed.map(&.type).sort_by!(&.value).should eq gathered.map(&.type).sort_by!(&.value)
  end
end
