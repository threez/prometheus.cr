require "../spec_helper"
require "../../src/prometheus/server"
require "../../src/prometheus/scraper"

private def with_server(bearer_token : String? = nil, &)
  registry = Prometheus::Registry.new
  registry.counter("hits", "Hits").inc(3)
  server = Prometheus::Server.new(registry, port: 0, bearer_token: bearer_token)
  address = server.bind
  spawn { server.listen }
  Fiber.yield
  begin
    yield "http://127.0.0.1:#{address.port}/metrics"
  ensure
    server.close
  end
end

describe Prometheus::Scraper do
  it "scrapes and parses an exporter (OpenMetrics negotiated)" do
    with_server do |url|
      families = Prometheus::Scraper.new(url).scrape
      sample_value!(families, "hits_total").should eq 3.0
      families.find! { |family| family.name == "hits_total" }.type.should eq Prometheus::MetricType::Counter
    end
  end

  it "sends the bearer token" do
    with_server(bearer_token: "tok") do |url|
      expect_raises(Prometheus::Error, /status 401/) { Prometheus::Scraper.new(url).scrape }
      Prometheus::Scraper.new(url, bearer_token: "tok").scrape.should_not be_empty
    end
  end

  it "refuses oversized responses" do
    with_server do |url|
      expect_raises(Prometheus::Error, /exceeds 10 bytes|Parse|line/) { Prometheus::Scraper.new(url, max_bytes: 10_i64).scrape }
    end
  end

  it "fails for unreachable targets and bad urls" do
    expect_raises(Socket::ConnectError) { Prometheus::Scraper.new("http://127.0.0.1:1/metrics").scrape }
    expect_raises(ArgumentError) { Prometheus::Scraper.new("ftp://example.com/metrics") }
  end

  it "reports 404s" do
    with_server do |url|
      expect_raises(Prometheus::Error, /status 404/) { Prometheus::Scraper.new(url.sub("/metrics", "/nope")).scrape }
    end
  end
end
