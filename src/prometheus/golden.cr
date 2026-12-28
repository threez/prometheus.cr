require "http/server"
require "./../prometheus"

module Prometheus
  # Standardized SRE instrumentation: the four golden signals (latency,
  # traffic, errors, saturation) with fixed metric names and labels, so every
  # service looks the same on dashboards and in alerts. See `docs/golden-signals.md`.
  #
  # - Latency: `golden_request_duration_seconds{service,route,method,outcome}` (histogram)
  # - Traffic: `golden_requests_total{service,route,method,status}`
  # - Errors: `golden_errors_total{service,route,method,kind}`
  # - Saturation: `golden_saturation_ratio{service,resource}` and `golden_in_flight_requests{service}`
  # - USE (resources): `golden_resource_utilization_ratio`, `golden_resource_saturation`, `golden_resource_errors_total`
  #
  # The request metrics are also the **RED** method (rate, errors, duration);
  # `Service#resource` provides the **USE** method (utilization, saturation,
  # errors) for queues, pools and other resources.
  #
  # ```
  # service = Prometheus::Golden::Service.new("api", registry)
  # service.observe("/orders/:id", "GET") do |call|
  #   call.status = "200"
  #   load_order
  # end
  # service.saturation("worker_pool") { busy.to_f / size }
  # ```
  module Golden
    # Latency buckets (seconds) from 1ms to 30s.
    LATENCY_BUCKETS = [0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0]

    HTTP_METHODS = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]

    # The metrics shared by all services of one registry (created once per
    # registry, so several services never clash on metric names). Also a
    # collector for the pull-time saturation probes.
    class Metrics
      include Collector

      @@instances = {} of UInt64 => Metrics
      @@mutex = Mutex.new

      # Returns the metrics of `registry`, registering them on first use.
      def self.for(registry : Registry) : Metrics
        @@mutex.synchronize do
          @@instances[registry.object_id] ||= new(registry)
        end
      end

      getter duration : Histogram
      getter requests : Counter
      getter errors : Counter
      getter in_flight : Gauge
      getter utilization : Gauge
      getter resource_saturation : Gauge
      getter resource_errors : Counter

      @probes = {} of {String, String} => Proc(Float64)
      @registry : Registry
      @probe_mutex = Mutex.new

      # Holding the registry keeps its `object_id` unique for the cache above.
      private def initialize(@registry : Registry)
        @duration = registry.histogram("golden_request_duration_seconds",
          "Request latency in seconds by outcome (success/error).",
          ["service", "route", "method", "outcome"], buckets: LATENCY_BUCKETS)
        @requests = registry.counter("golden_requests_total",
          "Requests handled (traffic). Status is an HTTP class like 2xx or ok/error.",
          ["service", "route", "method", "status"])
        @errors = registry.counter("golden_errors_total",
          "Failed requests by kind (exception, http_5xx, timeout, ...).",
          ["service", "route", "method", "kind"])
        @in_flight = registry.gauge("golden_in_flight_requests", "Requests currently being handled.", ["service"])
        @utilization = registry.gauge("golden_resource_utilization_ratio",
          "USE: fraction of time or capacity a resource is busy (0..1).", ["service", "resource"])
        @resource_saturation = registry.gauge("golden_resource_saturation",
          "USE: amount of queued or waiting work of a resource.", ["service", "resource"])
        @resource_errors = registry.counter("golden_resource_errors_total",
          "USE: errors of a resource.", ["service", "resource"])
        registry.register self
      end

      def set_probe(service : String, resource : String, probe : Proc(Float64)) : Nil
        @probe_mutex.synchronize { @probes[{service, resource}] = probe }
      end

      def family_names : Array(String)
        ["golden_saturation_ratio"]
      end

      def collect : Array(MetricFamily)
        probes = @probe_mutex.synchronize { @probes.to_a }
        family = MetricFamily.new("golden_saturation_ratio",
          "Saturation: how full a resource is (0..1, above 1 means overloaded).", MetricType::Gauge)
        probes.each do |(service, resource), probe|
          value = begin
            probe.call
          rescue
            Float64::NAN
          end
          family.add("golden_saturation_ratio", value, [{"service", service}, {"resource", resource}])
        end
        [family]
      end
    end

    # State of one observed request. Set `status` (default `"ok"`) and
    # `error_kind` while handling it.
    class Call
      property status : String = "ok"
      property error_kind : String?

      # Route template learned while handling the request (set by routers that
      # only resolve it after dispatching). Overrides the route given to `observe`.
      property route : String?
    end

    # USE method helper for one resource (connection pool, queue, disk, ...).
    class Resource
      getter name : String

      def initialize(@service : String, @name : String, @metrics : Metrics)
        @utilization = @metrics.utilization.labels(@service, @name)
        @saturation = @metrics.resource_saturation.labels(@service, @name)
        @errors = @metrics.resource_errors.labels(@service, @name)
      end

      # Fraction of capacity in use, 0..1.
      def utilization=(ratio : Number) : Nil
        @utilization.set(ratio)
      end

      # Queued or waiting work (queue length, waiters, ...).
      def saturation=(amount : Number) : Nil
        @saturation.set(amount)
      end

      def error(count : Int = 1) : Nil
        @errors.inc(count)
      end
    end

    class Service
      getter name : String
      getter metrics : Metrics

      def initialize(@name : String, registry : Registry = Registry.default)
        raise ArgumentError.new("service name must not be empty") if @name.empty?
        @metrics = Metrics.for(registry)
      end

      # Runs the block as one request: tracks in-flight requests and records
      # latency, traffic and (for exceptions, which are re-raised, or when
      # `call.error_kind` is set) errors.
      def observe(route : String, method : String = "", & : Call -> T) : T forall T
        call = Call.new
        in_flight = @metrics.in_flight.labels(@name)
        in_flight.inc
        start = Time.instant
        begin
          yield call
        rescue ex
          call.status = "error"
          call.error_kind ||= "exception"
          raise ex
        ensure
          in_flight.dec
          record(route, method, call, (Time.instant - start).total_seconds)
        end
      end

      # Observes one HTTP exchange: like `observe`, but takes the method from
      # the request (unknown methods become `other`) and derives the status
      # class from the response. The block runs the actual handler; it may set
      # `call.route` once the route template is known. A missing route
      # becomes `other`, never the raw path.
      def observe_http(context : HTTP::Server::Context, route : String? = nil, & : Call -> Nil) : Nil
        method = request_method(context.request)
        observe(route || Handler::OTHER, method) do |call|
          yield call
          code = context.response.status_code
          call.status = "#{code // 100}xx"
          call.error_kind = "http_5xx" if code >= 500
        end
      end

      # Wraps `handler` so every request is recorded under the fixed `route`
      # template. For routers that hide the matched pattern; for Kemal and Mux
      # use `Handler.kemal` and `Handler.mux` instead:
      #
      # ```
      # router.get("/users/:id", service.instrument("/users/:id", users_handler))
      # ```
      def instrument(route : String, handler : HTTP::Handler) : HTTP::Handler
        RouteHandler.new(self, route, handler)
      end

      # Block form of `instrument`; returns a proc usable wherever a
      # `HTTP::Handler::HandlerProc` is accepted:
      #
      # ```
      # router.get("/users/:id", &service.instrument("/users/:id") { |context| show(context) })
      # ```
      def instrument(route : String, &block : HTTP::Server::Context -> _) : HTTP::Handler::HandlerProc
        ->(context : HTTP::Server::Context) do
          observe_http(context, route) { |_| block.call(context) }
          nil
        end
      end

      protected def request_method(request : HTTP::Request) : String
        HTTP_METHODS.includes?(request.method) ? request.method : Handler::OTHER
      end

      # Records an error without a request, e.g. from a background job.
      def error(route : String, kind : String, method : String = "") : Nil
        @metrics.errors.labels(@name, route, method, kind).inc
      end

      # Reports a saturation ratio from a probe evaluated at scrape time.
      def saturation(resource : String, &probe : -> Float64) : Nil
        @metrics.set_probe(@name, resource, probe)
      end

      # Reports a fixed saturation ratio.
      def saturation(resource : String, ratio : Float64) : Nil
        @metrics.set_probe(@name, resource, -> { ratio })
      end

      # USE helper for a resource of this service.
      def resource(name : String) : Resource
        Resource.new(@name, name, @metrics)
      end

      private def record(route : String, method : String, call : Call, seconds : Float64) : Nil
        error_kind = call.error_kind
        route = call.route || route
        @metrics.requests.labels(@name, route, method, call.status).inc
        @metrics.duration.labels(@name, route, method, error_kind ? "error" : "success").observe(seconds)
        @metrics.errors.labels(@name, route, method, error_kind).inc if error_kind
      end
    end

    # `HTTP::Handler` instrumenting every request with the golden signals.
    #
    # The `route` label never contains the raw request path: paths are mapped to
    # one of the given templates (`/users/:id`, `:name` matches one segment),
    # everything else becomes `other`. Unknown HTTP methods become `other`.
    # This keeps label cardinality bounded no matter what clients send.
    #
    # ```
    # server = HTTP::Server.new([
    #   Prometheus::Golden::Handler.new(service, ["/", "/orders", "/orders/:id"]),
    #   app,
    # ])
    # ```
    #
    # Frameworks that already know the matched route template can supply it
    # with a resolver block instead of a list. The block runs after the request
    # was handled (also when it raised), so routers have populated the context;
    # return `nil` for "not found". For Kemal use `require "prometheus/golden/kemal"`
    # and `Handler.kemal(service)`, for Mux `require "prometheus/golden/mux"` and
    # `Handler.mux(service)`:
    #
    # ```
    # add_handler Prometheus::Golden::Handler.new(service) { |context| context.route_found? ? context.route.path : nil }
    # ```
    #
    # Only return bounded values (registered templates), never the request path.
    class Handler
      include HTTP::Handler

      OTHER = "other"

      @resolver : Proc(HTTP::Server::Context, String?)?

      def initialize(@service : Service, &@resolver : HTTP::Server::Context -> String?)
        @exact = {} of String => String
        @templates = [] of {Array(String), String}
      end

      def initialize(@service : Service, routes : Array(String))
        @exact = {} of String => String
        @templates = [] of {Array(String), String}
        routes.each do |route|
          if route.includes?(':')
            @templates << {route.split('/'), route}
          else
            @exact[route] = route
          end
        end
      end

      # Maps a request path to its template, or `other`.
      def route_for(path : String) : String
        if route = @exact[path]?
          return route
        end
        segments = path.split('/')
        @templates.each do |(pattern, template)|
          next unless pattern.size == segments.size
          matches = pattern.zip(segments).all? do |expected, actual|
            expected.starts_with?(':') ? !actual.empty? : expected == actual
          end
          return template if matches
        end
        OTHER
      end

      def call(context : HTTP::Server::Context) : Nil
        resolver = @resolver
        if resolver
          @service.observe_http(context) do |call|
            call_next(context)
          ensure
            call.route = resolve(resolver, context)
          end
        else
          @service.observe_http(context, route_for(context.request.path)) { |_| call_next(context) }
        end
      end

      # A faulty resolver must never break request handling.
      private def resolve(resolver : Proc(HTTP::Server::Context, String?), context : HTTP::Server::Context) : String
        resolver.call(context) || OTHER
      rescue
        OTHER
      end
    end

    # Records every request passing through `handler` under one fixed route
    # template. Built by `Service#instrument`.
    class RouteHandler
      include HTTP::Handler

      def initialize(@service : Service, @route : String, @handler : HTTP::Handler)
      end

      def call(context : HTTP::Server::Context) : Nil
        @service.observe_http(context, @route) { |_| @handler.call(context) }
      end
    end
  end
end
