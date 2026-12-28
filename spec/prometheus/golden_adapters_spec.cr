require "../spec_helper"
require "../../src/prometheus/golden/kemal"
require "../../src/prometheus/golden/mux"

private def new_service
  registry = Prometheus::Registry.new
  {Prometheus::Golden::Service.new("api", registry), registry}
end

private def context_for(method : String, path : String) : {HTTP::Server::Context, IO::Memory}
  io = IO::Memory.new
  {HTTP::Server::Context.new(HTTP::Request.new(method, path), HTTP::Server::Response.new(io)), io}
end

private class StatusHandler
  include HTTP::Handler

  def initialize(@status : Int32)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status_code = @status
  end
end

private def requests(families, route : String, method : String, status : String) : Float64?
  sample_value(families, "golden_requests_total", [{"service", "api"}, {"route", route}, {"method", method}, {"status", status}])
end

describe "Golden::Handler with a resolver" do
  it "uses the route returned by the resolver after the request ran" do
    service, registry = new_service
    handler = Prometheus::Golden::Handler.new(service) { |context| context.request.headers["X-Route"]? }
    handler.next = ->(context : HTTP::Server::Context) do
      context.request.headers["X-Route"] = "/users/:id" # a router learns the template while dispatching
      nil
    end
    context, _ = context_for("GET", "/users/12345")
    handler.call(context)
    requests(registry.gather, "/users/:id", "GET", "2xx").should eq 1.0
  end

  it "falls back to other when the resolver returns nil or raises" do
    service, registry = new_service
    {Prometheus::Golden::Handler.new(service) { |_| nil },
     Prometheus::Golden::Handler.new(service) { |_| raise "boom" }}.each do |handler|
      handler.next = ->(_context : HTTP::Server::Context) { nil }
      context, _ = context_for("GET", "/secret/#{Random.rand(1000)}")
      handler.call(context)
    end
    requests(registry.gather, "other", "GET", "2xx").should eq 2.0
  end

  it "resolves the route even when the downstream handler raises" do
    service, registry = new_service
    handler = Prometheus::Golden::Handler.new(service) { |_| "/fail" }
    handler.next = ->(_context : HTTP::Server::Context) { raise "kaboom" }
    context, _ = context_for("GET", "/fail")
    expect_raises(Exception, "kaboom") { handler.call(context) }
    families = registry.gather
    requests(families, "/fail", "GET", "error").should eq 1.0
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "/fail"}, {"method", "GET"}, {"kind", "exception"}]).should eq 1.0
  end
end

describe "Golden::Service#instrument with Mux::Router" do
  it "records the registered template, not the path" do
    service, registry = new_service
    router = Mux::Router.new
    router.get("/users/:id", &service.instrument("/users/:id") { |context| context.response.print("user #{context.request.path_param("id")}") })
    router.post("/orders", service.instrument("/orders", StatusHandler.new(503)))

    ["/users/1", "/users/2", "/users/999"].each do |path|
      context, io = context_for("GET", path)
      router.call(context)
      context.response.flush
      io.to_s.should contain "user #{path.split('/').last}"
    end
    context, _ = context_for("POST", "/orders")
    router.call(context)

    families = registry.gather
    requests(families, "/users/:id", "GET", "2xx").should eq 3.0
    requests(families, "/orders", "POST", "5xx").should eq 1.0
    sample_value!(families, "golden_errors_total", [{"service", "api"}, {"route", "/orders"}, {"method", "POST"}, {"kind", "http_5xx"}]).should eq 1.0
    # No series carries a raw path.
    families.find! { |family| family.name == "golden_requests_total" }.samples.size.should eq 2
  end

  it "counts exceptions raised by an instrumented block" do
    service, registry = new_service
    proc = service.instrument("/boom") { |_| raise "nope" }
    context, _ = context_for("GET", "/boom")
    expect_raises(Exception, "nope") { proc.call(context) }
    requests(registry.gather, "/boom", "GET", "error").should eq 1.0
  end
end

describe "Prometheus::Golden::Handler.mux" do
  it "uses the Mux route template and other for unrouted requests" do
    service, registry = new_service
    router = Mux::Router.new
    router.get("/users/:id") { |context| context.response.print("user #{context.request.path_param("id")}") }
    router.post("/orders", StatusHandler.new(503))
    router.get("/raise") { |_| raise "route exploded" }
    handler = Prometheus::Golden::Handler.mux(service)
    handler.next = router

    {"/users/1", "/users/2", "/nothing-here-#{Random.rand(1000)}"}.each do |path|
      context, _ = context_for("GET", path)
      handler.call(context)
    end
    context, _ = context_for("POST", "/orders")
    handler.call(context)
    context, _ = context_for("GET", "/raise")
    expect_raises(Exception, "route exploded") { handler.call(context) }

    families = registry.gather
    requests(families, "/users/:id", "GET", "2xx").should eq 2.0
    requests(families, "/orders", "POST", "5xx").should eq 1.0
    requests(families, "/raise", "GET", "error").should eq 1.0
    requests(families, "other", "GET", "4xx").should eq 1.0
    # No series carries a raw path.
    families.find! { |family| family.name == "golden_requests_total" }.samples.size.should eq 4
  end
end

describe "Prometheus::Golden::Handler.kemal" do
  it "uses the Kemal route template and other for unrouted requests" do
    service, registry = new_service
    Kemal::RouteHandler::INSTANCE.add_route("GET", "/kemal/users/:id") { |env| "user #{env.params.url["id"]}" }
    Kemal::RouteHandler::INSTANCE.add_route("GET", "/kemal/fail") { |env| env.response.status_code = 500; "failed" }
    Kemal::RouteHandler::INSTANCE.add_route("GET", "/kemal/raise") { |_| raise "route exploded" }
    handler = Prometheus::Golden::Handler.kemal(service)
    handler.next = Kemal::RouteHandler::INSTANCE

    {"/kemal/users/1", "/kemal/users/2", "/kemal/fail"}.each do |path|
      context, _ = context_for("GET", path)
      handler.call(context)
    end
    context, _ = context_for("GET", "/kemal/nothing-here-#{Random.rand(1000)}")
    begin
      handler.call(context) # Kemal's router answers unknown paths by raising NotFound
    rescue Kemal::Exceptions::RouteNotFound
    end
    context, _ = context_for("GET", "/kemal/raise")
    expect_raises(Exception, "route exploded") { handler.call(context) }

    families = registry.gather
    requests(families, "/kemal/users/:id", "GET", "2xx").should eq 2.0
    requests(families, "/kemal/fail", "GET", "5xx").should eq 1.0
    requests(families, "other", "GET", "error").should eq 1.0
    requests(families, "/kemal/raise", "GET", "error").should eq 1.0
  end
end
