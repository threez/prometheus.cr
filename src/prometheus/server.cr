require "http/server"
require "compress/gzip"
require "base64"
require "crypto/subtle"
require "digest/sha256"
require "./../prometheus"

module Prometheus
  # Serves a `Registry` over HTTP.
  #
  # `Server::Handler` is an `HTTP::Handler` that can be mounted into any
  # `HTTP::Server` (or called from a router, see `Handler#serve`).
  # `Server` is a ready to use listener that is **loopback-only by default** and
  # meant to run on a port separate from your application.
  #
  # ```
  # registry = Prometheus::Registry.new
  # Prometheus.register_runtime(registry)
  # server = Prometheus::Server.new(registry, port: 9464, bearer_token: ENV["METRICS_TOKEN"]?)
  # spawn { server.listen }
  # ```
  class Server
    # Credentials checked by the handler. Comparison is constant time.
    struct Auth
      getter bearer_token : String?
      getter basic : {String, String}?

      def initialize(@bearer_token : String? = nil, @basic : {String, String}? = nil)
      end

      def none? : Bool
        @bearer_token.nil? && @basic.nil?
      end

      def authorized?(header : String?) : Bool
        return true if none?
        return false unless header
        scheme, _, credentials = header.partition(' ')
        if (token = @bearer_token) && scheme.compare("Bearer", case_insensitive: true) == 0
          return same?(credentials, token)
        end
        if (basic = @basic) && scheme.compare("Basic", case_insensitive: true) == 0
          decoded = begin
            Base64.decode_string(credentials)
          rescue Base64::Error
            return false
          end
          user, password = basic
          return same?(decoded, "#{user}:#{password}")
        end
        false
      end

      # Constant-time comparison; hashing first hides the length as well.
      private def same?(given : String, expected : String) : Bool
        Crypto::Subtle.constant_time_compare(
          Digest::SHA256.digest(given), Digest::SHA256.digest(expected))
      end
    end

    # `HTTP::Handler` answering scrapes of `path` (default `/metrics`).
    #
    # * `GET`/`HEAD` only, otherwise `405`
    # * optional bearer/basic authentication (`401`)
    # * at most `max_concurrent` scrapes at once (`503`)
    # * content negotiation: OpenMetrics when the `Accept` header asks for it,
    #   text format 0.0.4 otherwise; gzip when accepted
    # * `self_metrics`: registers `prometheus_http_requests_total{code}` and
    #   `prometheus_scrape_duration_seconds` in the registry
    class Handler
      include HTTP::Handler

      getter registry : Registry
      getter path : String

      def initialize(@registry : Registry = Registry.default, @path : String = "/metrics",
                     bearer_token : String? = nil, basic_auth : {String, String}? = nil,
                     @max_concurrent : Int32 = 4, @gzip : Bool = true, self_metrics : Bool = true)
        @auth = Auth.new(bearer_token, basic_auth)
        @in_flight = Atomic(Int32).new(0)
        @requests = Counter.new("prometheus_http_requests", "Scrape requests by HTTP status code.", ["code"])
        @duration = Histogram.new("prometheus_scrape_duration_seconds", "Time spent gathering and encoding metrics.",
          buckets: [0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1.0, 5.0])
        if self_metrics
          @registry.register @requests
          @registry.register @duration
        end
      end

      def call(context : HTTP::Server::Context) : Nil
        if context.request.path == @path
          serve(context)
        else
          call_next(context)
        end
      end

      # Handles the request regardless of its path; use this to mount the
      # handler on a router route.
      def serve(context : HTTP::Server::Context) : Nil
        request = context.request
        response = context.response
        unless {"GET", "HEAD"}.includes?(request.method)
          response.headers["Allow"] = "GET, HEAD"
          return reply(response, 405, "method not allowed\n")
        end
        unless @auth.authorized?(request.headers["Authorization"]?)
          response.headers["WWW-Authenticate"] = @auth.bearer_token ? "Bearer" : "Basic realm=\"metrics\", charset=\"UTF-8\""
          return reply(response, 401, "unauthorized\n")
        end
        if @in_flight.add(1) >= @max_concurrent
          @in_flight.sub(1)
          response.headers["Retry-After"] = "1"
          return reply(response, 503, "too many concurrent scrapes\n")
        end
        begin
          scrape(request, response)
        ensure
          @in_flight.sub(1)
        end
      end

      private def scrape(request : HTTP::Request, response : HTTP::Server::Response) : Nil
        start = Time.instant
        openmetrics = (request.headers["Accept"]? || "").includes?("application/openmetrics-text")
        families = @registry.gather
        response.content_type = openmetrics ? Encoder::OpenMetrics::CONTENT_TYPE : Encoder::Text::CONTENT_TYPE
        @requests.labels("200").inc
        if request.method == "HEAD"
          return
        end
        if @gzip && accepts_gzip?(request)
          response.headers["Content-Encoding"] = "gzip"
          Compress::Gzip::Writer.open(response) { |gzip| encode(openmetrics, families, gzip) }
        else
          encode(openmetrics, families, response)
        end
        @duration.observe((Time.instant - start).total_seconds)
      end

      # Whether `Accept-Encoding` lists gzip without refusing it (`gzip;q=0`).
      private def accepts_gzip?(request : HTTP::Request) : Bool
        (request.headers["Accept-Encoding"]? || "").split(',').any? do |entry|
          coding, _, params = entry.partition(';')
          coding.strip.compare("gzip", case_insensitive: true) == 0 && !params.strip.matches?(/\Aq=0(\.0*)?\z/i)
        end
      end

      private def encode(openmetrics : Bool, families : Array(MetricFamily), io : IO) : Nil
        openmetrics ? Encoder::OpenMetrics.encode(families, io) : Encoder::Text.encode(families, io)
      end

      private def reply(response : HTTP::Server::Response, code : Int32, body : String) : Nil
        @requests.labels(code.to_s).inc
        response.status_code = code
        response.content_type = "text/plain; charset=utf-8"
        response.print body
      end
    end

    getter host : String
    getter port : Int32
    getter handler : Handler

    @bound = false

    def initialize(registry : Registry = Registry.default, @host : String = "127.0.0.1", @port : Int32 = 9464,
                   path : String = "/metrics", bearer_token : String? = nil, basic_auth : {String, String}? = nil,
                   @tls : OpenSSL::SSL::Context::Server? = nil, max_concurrent : Int32 = 4, gzip : Bool = true,
                   self_metrics : Bool = true)
      @handler = Handler.new(registry, path, bearer_token, basic_auth, max_concurrent, gzip, self_metrics)
      @http = HTTP::Server.new([@handler] of HTTP::Handler) do |context|
        context.response.status_code = 404
        context.response.content_type = "text/plain; charset=utf-8"
        context.response.print "not found\n"
      end
      @http.max_request_line_size = 4096
      @http.max_headers_size = 8192
    end

    # Binds the socket; useful to learn the port when `port` is 0.
    def bind : Socket::IPAddress
      address = if tls = @tls
                  @http.bind_tls(@host, @port, tls)
                else
                  @http.bind_tcp(@host, @port)
                end
      @bound = true
      address
    end

    # Blocks serving requests until `#close`.
    def listen : Nil
      bind unless @bound
      @http.listen
    end

    def close : Nil
      @http.close
    end
  end
end
