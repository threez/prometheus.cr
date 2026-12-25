require "spec"
require "json"
require "http/client"
require "../../src/prometheus"
require "../../src/prometheus/runtime"
require "../../src/prometheus/process"
require "../../src/prometheus/golden"
require "../../src/prometheus/server"
require "../../src/prometheus/push"
require "../../src/prometheus/scraper"

# Integration tests against real servers. Each part is skipped unless its variable is set, so a plain `crystal spec` stays offline. CI runs them
# (see .github/workflows/ci.yml) or manually:
#
#   PROMETHEUS_URL=http://localhost:9090 PUSHGATEWAY_URL=http://localhost:9091 \
#     EXPOSITION_OUT=/tmp/metrics.txt crystal spec spec/integration/integration_spec.cr
#
# Each part is skipped when its environment variable is unset.

PROMETHEUS_URL  = ENV["PROMETHEUS_URL"]?
PUSHGATEWAY_URL = ENV["PUSHGATEWAY_URL"]?
EXPOSITION_OUT  = ENV["EXPOSITION_OUT"]?

# Polls `block` until it returns a non-nil value or `timeout` elapses.
def eventually(timeout : Time::Span = 30.seconds, & : -> T?) : T forall T
  deadline = Time.instant + timeout
  loop do
    if value = yield
      return value
    end
    raise "timed out after #{timeout}" if Time.instant > deadline
    sleep 500.milliseconds
  end
end

# Runs an instant query and returns `{labels, value}` for each result.
def promql(base : String, query : String) : Array({Hash(String, String), Float64})
  response = HTTP::Client.get("#{base}/api/v1/query?#{URI::Params.encode({"query" => query})}")
  raise "query failed: #{response.status_code} #{response.body}" unless response.success?
  json = JSON.parse(response.body)
  json["data"]["result"].as_a.map do |item|
    labels = item["metric"].as_h.transform_values(&.as_s)
    {labels, item["value"][1].as_s.to_f64}
  end
end

# Waits until the query returns at least one series.
def wait_for(base : String, query : String) : Array({Hash(String, String), Float64})
  eventually { promql(base, query).tap { |result| break if result.empty? } }
end

def build_registry(prefix : String) : Prometheus::Registry
  registry = Prometheus::Registry.new
  requests = registry.counter("#{prefix}_requests", "Requests.", ["method", "code"])
  requests.labels("GET", "200").inc(7)
  requests.labels("POST", "500").inc(2)
  registry.gauge("#{prefix}_temperature_celsius", "Temperature with \"quotes\" and \\ backslash.").set(21.5)
  latency = registry.histogram("#{prefix}_latency_seconds", "Latency.", buckets: [0.1, 0.5, 1.0])
  {0.05, 0.3, 0.3, 2.0}.each { |value| latency.observe(value) }
  registry.summary("#{prefix}_size_bytes", "Size.", quantiles: [0.5, 0.99]).observe(10.0)
  registry.info("#{prefix}_build", "Build info.", {"version" => "1.2.3"})
  registry
end

describe "remote write against a real Prometheus" do
  next unless base = PROMETHEUS_URL

  it "ingests counters, gauges, histograms and summaries with external labels" do
    registry = build_registry("integ_rw")
    Prometheus.register_runtime(registry)
    Prometheus::Push::RemoteWrite.new("#{base}/api/v1/write", external_labels: {"source" => "ci"}).push(registry)

    counter = wait_for(base, %(integ_rw_requests_total{source="ci"}))
    counter.size.should eq 2
    get = counter.find! { |(labels, _)| labels["method"] == "GET" }
    get[0].should eq({"__name__" => "integ_rw_requests_total", "method" => "GET", "code" => "200", "source" => "ci"})
    get[1].should eq 7.0
    counter.find! { |(labels, _)| labels["code"] == "500" }[1].should eq 2.0

    wait_for(base, "integ_rw_temperature_celsius").first[1].should eq 21.5

    # Histogram: cumulative buckets, +Inf, sum and count.
    buckets = wait_for(base, "integ_rw_latency_seconds_bucket")
    by_le = buckets.to_h { |(labels, value)| {labels["le"], value} }
    by_le.should eq({"0.1" => 1.0, "0.5" => 3.0, "1" => 3.0, "+Inf" => 4.0})
    promql(base, "integ_rw_latency_seconds_count").first[1].should eq 4.0
    promql(base, "integ_rw_latency_seconds_sum").first[1].should be_close(2.65, 1e-9)

    promql(base, %(integ_rw_size_bytes{quantile="0.5"})).first[1].should eq 10.0
    promql(base, "integ_rw_build_info").first[0]["version"].should eq "1.2.3"

    # Runtime metrics arrive with the standard names.
    wait_for(base, "crystal_gc_heap_bytes").first[1].should be > 0
  end

  it "rejects a malformed payload instead of silently dropping it" do
    response = HTTP::Client.post("#{base}/api/v1/write", HTTP::Headers{"Content-Encoding" => "snappy"}, "not snappy")
    response.success?.should be_false
  end
end

describe "Pushgateway client against a real Pushgateway" do
  next unless base = PUSHGATEWAY_URL

  it "pushes, replaces and deletes a group with a base64-encoded grouping label" do
    registry = build_registry("integ_pg")
    gateway = Prometheus::Push::Pushgateway.new(base, "integ_job", {"instance" => "host/with slash"})
    gateway.push(registry)

    scraped = Prometheus::Scraper.new("#{base}/metrics").scrape
    family = scraped.find! { |candidate| candidate.name == "integ_pg_requests_total" }
    family.samples.size.should eq 2
    family.samples.each do |sample|
      sample.labels.to_h["job"].should eq "integ_job"
      sample.labels.to_h["instance"].should eq "host/with slash"
    end

    # PUT replaces the whole group.
    replacement = Prometheus::Registry.new
    replacement.gauge("integ_pg_only", "Only metric.").set(1)
    gateway.push(replacement)
    names = Prometheus::Scraper.new("#{base}/metrics").scrape.map(&.name)
    names.should contain "integ_pg_only"
    names.should_not contain "integ_pg_requests_total"

    gateway.delete
    Prometheus::Scraper.new("#{base}/metrics").scrape.map(&.name).should_not contain "integ_pg_only"
  end
end

describe "exposition output" do
  next unless path = EXPOSITION_OUT

  it "writes the text exposition for promtool and round-trips through the parser" do
    registry = build_registry("integ_lint")
    Prometheus.register_runtime(registry)
    Prometheus.register_process(registry)
    golden = Prometheus::Golden::Service.new("api", registry)
    golden.observe("/users/:id", "GET") { }
    families = registry.gather
    File.write(path, Prometheus::Encoder::Text.encode(families))
    Prometheus::Parser.new.parse(File.read(path)).map(&.name).sort!.should eq families.map(&.name).sort!
  end
end

describe "Prometheus scraping our exposition server" do
  next unless base = PROMETHEUS_URL
  next unless port = ENV["SCRAPE_PORT"]?.try(&.to_i)

  registry = Prometheus::Registry.new({"env" => "ci"})
  registry.gauge("integ_scrape_temperature_celsius", "Temperature.", unit: "celsius").set(21.5)
  registry.counter("integ_scrape_requests", "Requests.", ["code"]).labels("200").inc(3)
  registry.histogram("integ_scrape_latency_seconds", "Latency.", buckets: [0.1, 1.0], unit: "seconds").observe(0.3)
  registry.summary("integ_scrape_size_bytes", "Size.", unit: "bytes").observe(10.0)
  registry.collect("integ_scrape_queue_depth") { |sink| sink.gauge("integ_scrape_queue_depth", "Queue depth.", 7) }
  server = Prometheus::Server.new(registry, port: port)
  spawn { server.listen }

  {"ours_openmetrics", "ours_text"}.each do |job|
    it "accepts the #{job} scrape and ingests every metric type" do
      eventually { promql(base, %(up{job="#{job}"})).find { |(_, value)| value == 1.0 } }

      wait_for(base, %(integ_scrape_temperature_celsius{job="#{job}",env="ci"})).first[1].should eq 21.5
      wait_for(base, %(integ_scrape_requests_total{job="#{job}",code="200",env="ci"})).first[1].should eq 3.0
      wait_for(base, %(integ_scrape_latency_seconds_count{job="#{job}",env="ci"})).first[1].should eq 1.0
      wait_for(base, %(integ_scrape_size_bytes_count{job="#{job}",env="ci"})).first[1].should eq 1.0
      wait_for(base, %(integ_scrape_queue_depth{job="#{job}",env="ci"})).first[1].should eq 7.0
    end
  end

  it "passes the unit to Prometheus metadata for OpenMetrics scrapes" do
    metadata = eventually do
      response = HTTP::Client.get("#{base}/api/v1/metadata?metric=integ_scrape_temperature_celsius")
      entries = JSON.parse(response.body)["data"]["integ_scrape_temperature_celsius"]?.try(&.as_a)
      entries.try(&.find { |entry| entry["unit"]?.try(&.as_s) == "celsius" })
    end
    metadata["type"].as_s.should eq "gauge"
  end
end
