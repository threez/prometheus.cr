require "../spec_helper"
require "../../src/prometheus/server"
require "http/client"

private def request(handler : Prometheus::Server::Handler, method = "GET", path = "/metrics", headers = HTTP::Headers.new, decompress = true)
  io = IO::Memory.new
  context = HTTP::Server::Context.new(HTTP::Request.new(method, path, headers), HTTP::Server::Response.new(io))
  handler.call(context)
  context.response.close
  io.rewind
  HTTP::Client::Response.from_io(io, decompress: decompress)
end

private def handler(**options)
  registry = Prometheus::Registry.new
  registry.gauge("up", "Up").set(1)
  Prometheus::Server::Handler.new(registry, **options)
end

describe Prometheus::Server::Handler do
  it "serves the text format" do
    response = request(handler)
    response.status_code.should eq 200
    response.headers["Content-Type"].should eq Prometheus::Encoder::Text::CONTENT_TYPE
    response.body.should contain "up 1\n"
  end

  it "negotiates OpenMetrics" do
    response = request(handler, headers: HTTP::Headers{"Accept" => "application/openmetrics-text;version=1.0.0,text/plain;q=0.5"})
    response.headers["Content-Type"].should eq Prometheus::Encoder::OpenMetrics::CONTENT_TYPE
    response.body.should end_with "# EOF\n"
  end

  it "compresses when accepted" do
    response = request(handler, headers: HTTP::Headers{"Accept-Encoding" => "gzip"}, decompress: false)
    response.headers["Content-Encoding"].should eq "gzip"
    body = Compress::Gzip::Reader.open(IO::Memory.new(response.body.to_slice), &.gets_to_end)
    body.should contain "up 1"
  end

  it "answers HEAD without a body" do
    request(handler, "HEAD").body.should eq ""
  end

  it "rejects other methods" do
    response = request(handler, "POST")
    response.status_code.should eq 405
    response.headers["Allow"].should eq "GET, HEAD"
  end

  it "passes other paths to the next handler" do
    h = handler
    called = false
    h.next = ->(_context : HTTP::Server::Context) { called = true; nil }
    request(h, path: "/other")
    called.should be_true
  end

  it "requires a bearer token" do
    h = handler(bearer_token: "s3cret")
    request(h).status_code.should eq 401
    request(h, headers: HTTP::Headers{"Authorization" => "Bearer nope"}).status_code.should eq 401
    request(h, headers: HTTP::Headers{"Authorization" => "Basic czNjcmV0"}).status_code.should eq 401
    request(h, headers: HTTP::Headers{"Authorization" => "Bearer s3cret"}).status_code.should eq 200
  end

  it "ignores the case of the authentication scheme" do
    request(handler(bearer_token: "s3cret"), headers: HTTP::Headers{"Authorization" => "bearer s3cret"}).status_code.should eq 200
    h = handler(basic_auth: {"prom", "pw"})
    request(h, headers: HTTP::Headers{"Authorization" => "BASIC " + Base64.strict_encode("prom:pw")}).status_code.should eq 200
  end

  it "does not compress when gzip is refused" do
    {"gzip;q=0", "gzip; q=0.0, identity", "deflate"}.each do |accept|
      request(handler, headers: HTTP::Headers{"Accept-Encoding" => accept}, decompress: false).headers["Content-Encoding"]?.should be_nil
    end
    {"gzip", "deflate, gzip;q=0.5"}.each do |accept|
      request(handler, headers: HTTP::Headers{"Accept-Encoding" => accept}, decompress: false).headers["Content-Encoding"]?.should eq "gzip"
    end
  end

  it "supports basic auth" do
    h = handler(basic_auth: {"prom", "pw"})
    response = request(h)
    response.status_code.should eq 401
    response.headers["WWW-Authenticate"].should start_with "Basic"
    request(h, headers: HTTP::Headers{"Authorization" => "Basic " + Base64.strict_encode("prom:pw")}).status_code.should eq 200
    request(h, headers: HTTP::Headers{"Authorization" => "Basic " + Base64.strict_encode("prom:bad")}).status_code.should eq 401
    request(h, headers: HTTP::Headers{"Authorization" => "Basic !!!"}).status_code.should eq 401
  end

  it "limits concurrent scrapes" do
    request(handler(max_concurrent: 0)).status_code.should eq 503
  end

  it "records its own metrics" do
    registry = Prometheus::Registry.new
    h = Prometheus::Server::Handler.new(registry)
    request(h)
    request(h, "POST")
    families = registry.gather
    sample_value!(families, "prometheus_http_requests_total", [{"code", "200"}]).should eq 1.0
    sample_value!(families, "prometheus_http_requests_total", [{"code", "405"}]).should eq 1.0
    sample_value!(families, "prometheus_scrape_duration_seconds_count").should eq 1.0
  end

  it "can skip its own metrics" do
    registry = Prometheus::Registry.new
    Prometheus::Server::Handler.new(registry, self_metrics: false)
    registry.gather.should be_empty
  end
end

describe Prometheus::Server do
  it "can listen after a failed attempt to bind" do
    blocker = TCPServer.new("127.0.0.1", 0)
    server = Prometheus::Server.new(Prometheus::Registry.new, port: blocker.local_address.port)
    expect_raises(Socket::BindError) { server.listen }
    blocker.close
    spawn do
      sleep 20.milliseconds
      server.close
    end
    server.listen
  end

  it "listens on a real socket" do
    registry = Prometheus::Registry.new
    registry.counter("hits", "Hits").inc
    server = Prometheus::Server.new(registry, port: 0)
    address = server.bind
    spawn { server.listen }
    Fiber.yield
    response = HTTP::Client.get("http://127.0.0.1:#{address.port}/metrics")
    response.status_code.should eq 200
    response.body.should contain "hits_total 1"
    HTTP::Client.get("http://127.0.0.1:#{address.port}/nope").status_code.should eq 404
    server.close
  end
end
