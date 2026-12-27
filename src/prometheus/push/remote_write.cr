require "http/client"
require "base64"
require "./snappy"
require "./protobuf"

module Prometheus
  module Push
    # Sends a registry to any Prometheus remote-write 1.0 receiver (Prometheus
    # with `--web.enable-remote-write-receiver`, Mimir, Thanos, VictoriaMetrics,
    # Grafana Cloud, ...).
    #
    # Large registries are split into batches of `batch_size` series. Failed
    # requests (network errors, 5xx, 429) are retried with exponential backoff;
    # other 4xx answers are permanent and raise immediately.
    #
    # ```
    # writer = Prometheus::Push::RemoteWrite.new("http://mimir:9009/api/v1/push",
    #   external_labels: {"instance" => "web-1"})
    # writer.push(registry)              # once
    # writer.start(registry, 15.seconds) # periodically, in a fiber
    # ```
    class RemoteWrite
      VERSION_HEADER = "0.1.0"

      getter uri : URI

      @fiber : Fiber?

      def initialize(url : String | URI, @external_labels : Hash(String, String) = {} of String => String,
                     @batch_size : Int32 = 500, @max_retries : Int32 = 3, @backoff : Time::Span = 500.milliseconds,
                     @timeout : Time::Span = 10.seconds, @bearer_token : String? = nil,
                     @basic_auth : {String, String}? = nil, @tls : OpenSSL::SSL::Context::Client? = nil,
                     @on_error : Proc(Exception, Nil)? = nil)
        @uri = url.is_a?(URI) ? url : URI.parse(url)
        raise ArgumentError.new("unsupported scheme #{@uri.scheme.inspect}") unless {"http", "https"}.includes?(@uri.scheme)
        raise ArgumentError.new("batch_size must be positive") unless @batch_size > 0
        @external_labels.each_key { |name| Names.validate_label_name!(name) }
        @stop = Channel(Nil).new
        @done = Channel(Nil).new
        @running = false
      end

      # Converts families to remote-write series. Samples without timestamp get `now`.
      # A series that already has an external label's name keeps its own value.
      def series(families : Array(MetricFamily), now : Time = Time.utc) : Array(Protobuf::Series)
        now_ms = now.to_unix_ms
        result = [] of Protobuf::Series
        families.each do |family|
          family.samples.each do |sample|
            labels = [{"__name__", sample.name}] of {String, String}
            sample.labels.each { |label| labels << label }
            @external_labels.each do |name, value|
              labels << {name, value} unless sample.labels.any? { |label, _| label == name }
            end
            labels.sort_by!(&.[0])
            result << Protobuf::Series.new(labels, [{sample.value, sample.timestamp || now_ms}])
          end
        end
        result
      end

      # Sends all series of `registry`, in batches.
      def push(registry : Registry = Registry.default) : Nil
        push(registry.gather)
      end

      def push(families : Array(MetricFamily)) : Nil
        series(families).each_slice(@batch_size) do |batch|
          send_batch(Snappy.encode(Protobuf.encode_write_request(batch)))
        end
      end

      # Pushes every `interval` in a background fiber until `#stop`. Errors are
      # passed to the `on_error` callback (and otherwise ignored) so that a
      # flaky receiver never takes the application down.
      def start(registry : Registry, interval : Time::Span = 15.seconds) : Nil
        return if @running
        @running = true
        stop = @stop = Channel(Nil).new
        done = @done = Channel(Nil).new
        @fiber = spawn do
          loop do
            begin
              push(registry)
            rescue ex
              @on_error.try &.call(ex)
            end
            select
            when stop.receive?
              break
            when timeout(interval)
            end
          end
        ensure
          done.close
        end
      end

      # Stops the periodic push and waits for one that is in progress, unless
      # called from the `on_error` callback.
      def stop : Nil
        return unless @running
        @running = false
        @stop.close
        @done.receive? unless @fiber == Fiber.current
      end

      private def send_batch(body : Bytes) : Nil
        attempt = 0
        delay = @backoff
        loop do
          return post(body)
        rescue ex : RetryableError | IO::Error | Socket::Error | IO::TimeoutError
          attempt += 1
          raise Error.new("remote write failed after #{attempt} attempts: #{ex.message}") if attempt > @max_retries
          sleep delay
          delay *= 2
        end
      end

      private class RetryableError < Exception; end

      private def post(body : Bytes) : Nil
        client = HTTP::Client.new(@uri, tls: @tls)
        client.connect_timeout = @timeout
        client.read_timeout = @timeout
        begin
          headers = HTTP::Headers{
            "Content-Type"                      => "application/x-protobuf",
            "Content-Encoding"                  => "snappy",
            "X-Prometheus-Remote-Write-Version" => VERSION_HEADER,
            "User-Agent"                        => "prometheus.cr/#{Prometheus::VERSION}",
          }
          @bearer_token.try { |token| headers["Authorization"] = "Bearer #{token}" }
          @basic_auth.try { |(user, password)| headers["Authorization"] = "Basic #{Base64.strict_encode("#{user}:#{password}")}" }
          response = client.post(@uri.request_target, headers, String.new(body))
          code = response.status_code
          return if 200 <= code < 300
          message = "receiver answered #{code}: #{response.body[0, 200]}"
          raise RetryableError.new(message) if code >= 500 || code == 429
          raise Error.new(message)
        ensure
          client.close
        end
      end
    end
  end
end
