require "../spec_helper"
require "../../src/prometheus/golden"

private def service(name = "api")
  registry = Prometheus::Registry.new
  {Prometheus::Golden::Service.new(name, registry), registry}
end

describe Prometheus::Golden::Service do
  it "records latency, traffic and success" do
    service, registry = service
    service.observe("/orders", "GET") { |call| call.status = "200"; :done }.should eq :done
    families = registry.gather
    sample_value!(families, "golden_requests_total", [{"service", "api"}, {"route", "/orders"}, {"method", "GET"}, {"status", "200"}]).should eq 1.0
    sample_value!(families, "golden_request_duration_seconds_count",
      [{"service", "api"}, {"route", "/orders"}, {"method", "GET"}, {"outcome", "success"}]).should eq 1.0
    sample_value!(families, "golden_in_flight_requests", [{"service", "api"}]).should eq 0.0
    sample_value(families, "golden_errors_total").should be_nil
  end

  it "records exceptions as errors and re-raises" do
    service, registry = service
    expect_raises(Exception, "boom") { service.observe("/x") { |_| raise "boom" } }
    families = registry.gather
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "/x"}, {"method", ""}, {"kind", "exception"}]).should eq 1.0
    sample_value!(families, "golden_requests_total", [{"service", "api"}, {"route", "/x"}, {"method", ""}, {"status", "error"}]).should eq 1.0
    sample_value!(families, "golden_request_duration_seconds_count",
      [{"service", "api"}, {"route", "/x"}, {"method", ""}, {"outcome", "error"}]).should eq 1.0
    sample_value!(families, "golden_in_flight_requests", [{"service", "api"}]).should eq 0.0
  end

  it "records explicit error kinds without exceptions" do
    service, registry = service
    service.observe("/y") do |call|
      call.status = "504"
      call.error_kind = "timeout"
    end
    service.error("job", "crash")
    families = registry.gather
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "/y"}, {"method", ""}, {"kind", "timeout"}]).should eq 1.0
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "job"}, {"method", ""}, {"kind", "crash"}]).should eq 1.0
  end

  it "tracks in-flight requests" do
    service, registry = service
    service.observe("/z") do |_|
      sample_value!(registry.gather, "golden_in_flight_requests", [{"service", "api"}]).should eq 1.0
    end
  end

  it "reports saturation from probes and constants" do
    service, registry = service
    busy = 3
    service.saturation("pool") { busy / 4.0 }
    service.saturation("disk", 0.5)
    service.saturation("broken") { raise "probe failed" }
    families = registry.gather
    sample_value!(families, "golden_saturation_ratio", [{"service", "api"}, {"resource", "pool"}]).should eq 0.75
    busy = 4
    sample_value!(registry.gather, "golden_saturation_ratio", [{"service", "api"}, {"resource", "pool"}]).should eq 1.0
    sample_value!(families, "golden_saturation_ratio", [{"service", "api"}, {"resource", "disk"}]).should eq 0.5
    sample_value!(families, "golden_saturation_ratio", [{"service", "api"}, {"resource", "broken"}]).nan?.should be_true
  end

  it "supports the USE method for resources" do
    service, registry = service
    db = service.resource("db")
    db.utilization = 0.4
    db.saturation = 7
    db.error
    db.error(2)
    db.name.should eq "db"
    families = registry.gather
    labels = [{"service", "api"}, {"resource", "db"}]
    sample_value!(families, "golden_resource_utilization_ratio", labels).should eq 0.4
    sample_value!(families, "golden_resource_saturation", labels).should eq 7.0
    sample_value!(families, "golden_resource_errors_total", labels).should eq 3.0
  end

  it "shares metrics between services of one registry" do
    registry = Prometheus::Registry.new
    a = Prometheus::Golden::Service.new("a", registry)
    b = Prometheus::Golden::Service.new("b", registry)
    a.observe("/") { |_| }
    b.observe("/") { |_| }
    a.metrics.should be b.metrics
    families = registry.gather
    sample_value!(families, "golden_requests_total", [{"service", "a"}, {"route", "/"}, {"method", ""}, {"status", "ok"}]).should eq 1.0
    sample_value!(families, "golden_requests_total", [{"service", "b"}, {"route", "/"}, {"method", ""}, {"status", "ok"}]).should eq 1.0
  end

  it "rejects empty service names" do
    expect_raises(ArgumentError) { Prometheus::Golden::Service.new("", Prometheus::Registry.new) }
  end
end

describe Prometheus::Golden::Handler do
  it "maps paths to templates and never uses raw paths" do
    service, _ = service
    handler = Prometheus::Golden::Handler.new(service, ["/", "/orders", "/orders/:id", "/a/:x/b/:y"])
    handler.route_for("/").should eq "/"
    handler.route_for("/orders").should eq "/orders"
    handler.route_for("/orders/42").should eq "/orders/:id"
    handler.route_for("/a/1/b/2").should eq "/a/:x/b/:y"
    handler.route_for("/orders/").should eq "other"
    handler.route_for("/orders/1/2").should eq "other"
    handler.route_for("/random-#{Random.rand(1000)}").should eq "other"
  end

  it "instruments responses" do
    service, registry = service
    handler = Prometheus::Golden::Handler.new(service, ["/ok", "/fail"])
    handler.next = ->(context : HTTP::Server::Context) do
      context.response.status_code = context.request.path == "/fail" ? 503 : 200
      nil
    end
    {"/ok" => "GET", "/fail" => "POST", "/scan1" => "BREW"}.each do |path, method|
      context = HTTP::Server::Context.new(HTTP::Request.new(method, path), HTTP::Server::Response.new(IO::Memory.new))
      handler.call(context)
    end
    families = registry.gather
    sample_value!(families, "golden_requests_total", [{"service", "api"}, {"route", "/ok"}, {"method", "GET"}, {"status", "2xx"}]).should eq 1.0
    sample_value!(families, "golden_requests_total", [{"service", "api"}, {"route", "/fail"}, {"method", "POST"}, {"status", "5xx"}]).should eq 1.0
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "/fail"}, {"method", "POST"}, {"kind", "http_5xx"}]).should eq 1.0
    sample_value!(families, "golden_requests_total", [{"service", "api"}, {"route", "other"}, {"method", "other"}, {"status", "2xx"}]).should eq 1.0
  end
end
