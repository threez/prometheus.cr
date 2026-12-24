require "http/client"
require "./parser"

module Prometheus
  # Fetches and parses the metrics of another exporter.
  #
  # ```
  # scraper = Prometheus::Scraper.new("http://localhost:9464/metrics", bearer_token: "secret")
  # families = scraper.scrape
  # ```
  class Scraper
    ACCEPT = "application/openmetrics-text;version=1.0.0;q=0.9,text/plain;version=0.0.4;q=0.5"

    getter uri : URI

    def initialize(url : String | URI, @timeout : Time::Span = 10.seconds, @max_bytes : Int64 = 16_i64 * 1024 * 1024,
                   @bearer_token : String? = nil, @tls : OpenSSL::SSL::Context::Client? = nil,
                   @parser_max_series : Int32 = Parser::DEFAULT_MAX_SERIES)
      @uri = url.is_a?(URI) ? url : URI.parse(url)
      raise ArgumentError.new("unsupported scheme #{@uri.scheme.inspect}") unless {"http", "https"}.includes?(@uri.scheme)
    end

    # Scrapes once. Raises `Prometheus::Error` for non-200 answers, oversized
    # bodies and malformed content, `IO::Error`/`Socket::Error` for network
    # problems.
    def scrape : Array(MetricFamily)
      client = HTTP::Client.new(@uri, tls: @tls)
      client.connect_timeout = @timeout
      client.read_timeout = @timeout
      begin
        headers = HTTP::Headers{"Accept" => ACCEPT}
        @bearer_token.try { |token| headers["Authorization"] = "Bearer #{token}" }
        client.get(@uri.request_target, headers) do |response|
          raise Error.new("scrape of #{@uri} failed with status #{response.status_code}") unless response.status_code == 200
          openmetrics = (response.content_type || "").starts_with?("application/openmetrics-text")
          body = IO::Sized.new(response.body_io, read_size: @max_bytes)
          families = Parser.new(openmetrics, max_series: @parser_max_series).parse(body)
          if body.read_remaining == 0 && response.body_io.peek.try { |bytes| !bytes.empty? }
            raise Error.new("response of #{@uri} exceeds #{@max_bytes} bytes")
          end
          return families
        end
      ensure
        client.close
      end
      raise Error.new("unreachable") # the block above always returns or raises
    end
  end
end
