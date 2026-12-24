require "http/client"
require "base64"

module Prometheus
  module Push
    # Pushes a registry to a [Pushgateway](https://github.com/prometheus/pushgateway),
    # meant for batch jobs that are too short-lived to be scraped.
    #
    # ```
    # gateway = Prometheus::Push::Pushgateway.new("http://pushgateway:9091", job: "nightly", grouping: {"instance" => "db1"})
    # gateway.push(registry) # replaces the whole group
    # gateway.add(registry)  # replaces only metrics with the same names
    # gateway.delete         # removes the group
    # ```
    class Pushgateway
      getter uri : URI

      def initialize(url : String | URI, @job : String, @grouping : Hash(String, String) = {} of String => String,
                     @timeout : Time::Span = 10.seconds, @bearer_token : String? = nil,
                     @basic_auth : {String, String}? = nil, @tls : OpenSSL::SSL::Context::Client? = nil)
        @uri = url.is_a?(URI) ? url : URI.parse(url)
        raise ArgumentError.new("unsupported scheme #{@uri.scheme.inspect}") unless {"http", "https"}.includes?(@uri.scheme)
        raise ArgumentError.new("job must not be empty") if @job.empty?
        @grouping.each_key { |name| Names.validate_label_name!(name) }
      end

      # `PUT`: replaces all metrics of the group.
      def push(registry : Registry = Registry.default) : Nil
        send("PUT", Encoder::Text.encode(registry.gather))
      end

      # `POST`: replaces only the metrics that are part of this push.
      def add(registry : Registry = Registry.default) : Nil
        send("POST", Encoder::Text.encode(registry.gather))
      end

      # `DELETE`: removes all metrics of the group.
      def delete : Nil
        send("DELETE", nil)
      end

      # URL path of the group, e.g. `/metrics/job/nightly/instance/db1`.
      def path : String
        String.build do |io|
          io << @uri.path.rstrip('/') << "/metrics"
          append_pair(io, "job", @job)
          @grouping.each { |name, value| append_pair(io, name, value) }
        end
      end

      # Values that are empty or contain `/` are sent as `name@base64/<b64url>`
      # (an empty value is encoded as `=`), everything else percent-encoded.
      private def append_pair(io : IO, name : String, value : String) : Nil
        if value.empty?
          io << '/' << name << "@base64/="
        elsif value.includes?('/')
          io << '/' << name << "@base64/" << Base64.urlsafe_encode(value, padding: false)
        else
          io << '/' << name << '/' << URI.encode_path_segment(value)
        end
      end

      private def send(method : String, body : String?) : Nil
        client = HTTP::Client.new(@uri, tls: @tls)
        client.connect_timeout = @timeout
        client.read_timeout = @timeout
        begin
          headers = HTTP::Headers.new
          headers["Content-Type"] = Encoder::Text::CONTENT_TYPE if body
          @bearer_token.try { |token| headers["Authorization"] = "Bearer #{token}" }
          @basic_auth.try { |(user, password)| headers["Authorization"] = "Basic #{Base64.strict_encode("#{user}:#{password}")}" }
          response = client.exec(method, path, headers, body)
          unless response.status_code.in?(200, 202)
            raise Error.new("pushgateway answered #{response.status_code}: #{response.body[0, 200]}")
          end
        ensure
          client.close
        end
      end
    end
  end
end
