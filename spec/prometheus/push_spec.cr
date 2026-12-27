require "../spec_helper"
require "../../src/prometheus/push"
require "../../src/prometheus/server"

# --- minimal protobuf reader to verify the wire format ------------------------

private class Reader
  def initialize(@bytes : Bytes)
    @pos = 0
  end

  def eof? : Bool
    @pos >= @bytes.size
  end

  def varint : UInt64
    result = 0_u64
    shift = 0
    loop do
      byte = @bytes[@pos]
      @pos += 1
      result |= (byte & 0x7f).to_u64 << shift
      return result if byte < 0x80
      shift += 7
    end
  end

  # Returns {field, wire_type}.
  def tag : {Int32, Int32}
    t = varint
    {(t >> 3).to_i, (t & 7).to_i}
  end

  def bytes : Bytes
    len = varint.to_i
    slice = @bytes[@pos, len]
    @pos += len
    slice
  end

  def double : Float64
    value = IO::ByteFormat::LittleEndian.decode(Float64, @bytes[@pos, 8])
    @pos += 8
    value
  end
end

private def decode_write_request(bytes : Bytes)
  result = [] of {Array({String, String}), Array({Float64, Int64})}
  reader = Reader.new(bytes)
  until reader.eof?
    field, _ = reader.tag
    field.should eq 1
    series = Reader.new(reader.bytes)
    labels = [] of {String, String}
    samples = [] of {Float64, Int64}
    until series.eof?
      f, _ = series.tag
      inner = Reader.new(series.bytes)
      if f == 1
        name = value = ""
        until inner.eof?
          lf, _ = inner.tag
          lf == 1 ? (name = String.new(inner.bytes)) : (value = String.new(inner.bytes))
        end
        labels << {name, value}
      else
        v = 0.0
        ts = 0_i64
        until inner.eof?
          sf, _ = inner.tag
          sf == 1 ? (v = inner.double) : (ts = inner.varint.to_i64!)
        end
        samples << {v, ts}
      end
    end
    result << {labels, samples}
  end
  result
end

# --- stub HTTP receiver ------------------------------------------------------

private def read_body(io : IO?) : Bytes
  memory = IO::Memory.new
  IO.copy(io, memory) if io
  memory.to_slice
end

private record Received, method : String, path : String, headers : HTTP::Headers, body : Bytes

private def with_receiver(statuses : Array(Int32) = [200], &)
  received = [] of Received
  server = HTTP::Server.new do |context|
    body = read_body(context.request.body)
    received << Received.new(context.request.method, context.request.resource, context.request.headers.dup, body)
    context.response.status_code = statuses[Math.min(received.size, statuses.size) - 1]
    context.response.print "answer"
  end
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  Fiber.yield
  begin
    yield "http://127.0.0.1:#{address.port}", received
  ensure
    server.close
  end
end

# Whether the block returns instead of blocking forever.
private def finishes?(&block : ->) : Bool
  done = Channel(Nil).new(1)
  spawn do
    block.call
    done.send(nil)
  end
  select
  when done.receive then true
  when timeout(5.seconds) then false
  end
end

# --- specs -----------------------------------------------------------------------

describe Prometheus::Push::Snappy do
  it "round-trips literal encoding for several sizes" do
    [0, 1, 59, 60, 61, 255, 256, 257, 65_535, 65_536, 70_000].each do |size|
      data = Bytes.new(size) { |i| (i % 251).to_u8 }
      Prometheus::Push::Snappy.decode(Prometheus::Push::Snappy.encode(data)).should eq data
    end
  end

  it "decodes copies (known vector)" do
    # "abcabcabc": literal "abc", copy len 6 offset 3 (1-byte offset form)
    encoded = Bytes[0x09, 0x08, 'a'.ord, 'b'.ord, 'c'.ord, 0x09, 0x03]
    String.new(Prometheus::Push::Snappy.decode(encoded)).should eq "abcabcabc"
  end

  it "decodes 2 and 4 byte offset copies" do
    # "abcd" + copy len 4 offset 4 via 2-byte offset (tag (4-1)<<2|2) and 4-byte offset (tag (4-1)<<2|3)
    two = Bytes[0x0c, 0x0c, 'a'.ord, 'b'.ord, 'c'.ord, 'd'.ord, 0x0e, 0x04, 0x00, 0x0e, 0x04, 0x00]
    String.new(Prometheus::Push::Snappy.decode(two)).should eq "abcdabcdabcd"
    four = Bytes[0x08, 0x0c, 'a'.ord, 'b'.ord, 'c'.ord, 'd'.ord, 0x0f, 0x04, 0x00, 0x00, 0x00]
    String.new(Prometheus::Push::Snappy.decode(four)).should eq "abcdabcd"
  end

  it "emits the documented preamble and literal tag" do
    Prometheus::Push::Snappy.encode("hello".to_slice).should eq Bytes[5, 0x10, 'h'.ord, 'e'.ord, 'l'.ord, 'l'.ord, 'o'.ord]
    Prometheus::Push::Snappy.encode(Bytes.empty).should eq Bytes[0]
  end

  it "rejects corrupt input" do
    decode = ->(bytes : Bytes) { Prometheus::Push::Snappy.decode(bytes) }
    expect_raises(Prometheus::Push::Snappy::Error, /varint/) { decode.call(Bytes[0x80]) }
    expect_raises(Prometheus::Push::Snappy::Error, /limit/) { Prometheus::Push::Snappy.decode(Bytes[0x80, 0x80, 0x80, 0x80, 0x10], 100_u64) }
    expect_raises(Prometheus::Push::Snappy::Error, /overruns input/) { decode.call(Bytes[5, 0x10, 'h'.ord]) }
    expect_raises(Prometheus::Push::Snappy::Error, /overruns output/) { decode.call(Bytes[1, 0x04, 'a'.ord, 'b'.ord]) }
    expect_raises(Prometheus::Push::Snappy::Error, /invalid copy offset/) { decode.call(Bytes[4, 0x01, 0x00, 0x00]) }
    expect_raises(Prometheus::Push::Snappy::Error, /invalid copy offset/) { decode.call(Bytes[4, 0x00, 'a'.ord, 0x01, 0x05]) }
    expect_raises(Prometheus::Push::Snappy::Error, /truncated/) { decode.call(Bytes[4, 0x00, 'a'.ord, 0x01]) }
    expect_raises(Prometheus::Push::Snappy::Error, /truncated/) { decode.call(Bytes[4, 0x00, 'a'.ord, 0x02, 0x01]) }
    expect_raises(Prometheus::Push::Snappy::Error, /truncated/) { decode.call(Bytes[4, 0x00, 'a'.ord, 0x03, 0x01, 0x00]) }
    expect_raises(Prometheus::Push::Snappy::Error, /truncated literal length/) { decode.call(Bytes[100, 0xf0]) }
    # Lengths and offsets that do not fit an Int32
    expect_raises(Prometheus::Push::Snappy::Error, /overruns input/) { decode.call(Bytes[5, 0xfc, 0x00, 0x00, 0x00, 0x80]) }
    expect_raises(Prometheus::Push::Snappy::Error, /overruns input/) { decode.call(Bytes[5, 0xfc, 0xff, 0xff, 0xff, 0x7f]) }
    expect_raises(Prometheus::Push::Snappy::Error, /overruns input/) { decode.call(Bytes[5, 0xfc, 0xff, 0xff, 0xff, 0xff]) }
    expect_raises(Prometheus::Push::Snappy::Error, /invalid copy offset/) { decode.call(Bytes[5, 0x00, 'a'.ord, 0x0f, 0x00, 0x00, 0x00, 0xf0]) }
    expect_raises(Prometheus::Push::Snappy::Error, /decoded 1 bytes, expected 5/) { decode.call(Bytes[5, 0x00, 'a'.ord]) }
    expect_raises(Prometheus::Push::Snappy::Error, /copy overruns output/) { decode.call(Bytes[5, 0x00, 'a'.ord, 0x1d, 0x01]) }
  end
end

describe Prometheus::Push::Protobuf do
  it "encodes labels and samples as remote write messages" do
    series = [Prometheus::Push::Protobuf::Series.new([{"__name__", "up"}, {"job", "x"}], [{1.5, 1234_i64}])]
    decoded = decode_write_request(Prometheus::Push::Protobuf.encode_write_request(series))
    decoded.should eq [{[{"__name__", "up"}, {"job", "x"}], [{1.5, 1234_i64}]}]
  end

  it "encodes large varints" do
    io = IO::Memory.new
    Prometheus::Push::Protobuf.write_varint(io, 300_u64)
    io.to_slice.should eq Bytes[0xac, 0x02]
  end
end

describe Prometheus::Push::RemoteWrite do
  it "builds sorted series with external labels and timestamps" do
    writer = Prometheus::Push::RemoteWrite.new("http://localhost:1/push", external_labels: {"env" => "test"})
    family = Prometheus::MetricFamily.new("m", "", Prometheus::MetricType::Gauge)
    family.add("m", 2.0, [{"z", "1"}, {"a", "2"}])
    family.add("m", 3.0, timestamp: 42_i64)
    series = writer.series([family], Time.unix_ms(1000))
    series[0].labels.should eq [{"__name__", "m"}, {"a", "2"}, {"env", "test"}, {"z", "1"}]
    series[0].samples.should eq [{2.0, 1000_i64}]
    series[1].samples.should eq [{3.0, 42_i64}]
  end

  it "does not repeat a label that is also an external label" do
    # Receivers reject the whole request when a series has duplicate labels.
    writer = Prometheus::Push::RemoteWrite.new("http://localhost:1/push", external_labels: {"env" => "test"})
    family = Prometheus::MetricFamily.new("m", "", Prometheus::MetricType::Gauge).add("m", 2.0, [{"env", "own"}])
    writer.series([family]).first.labels.should eq [{"__name__", "m"}, {"env", "own"}]
  end

  it "posts snappy compressed protobuf" do
    with_receiver do |url, received|
      registry = Prometheus::Registry.new
      registry.counter("hits", "Hits").inc(4)
      Prometheus::Push::RemoteWrite.new("#{url}/api/v1/push", bearer_token: "tok").push(registry)
      received.size.should eq 1
      request = received.first
      request.method.should eq "POST"
      request.path.should eq "/api/v1/push"
      request.headers["Content-Encoding"].should eq "snappy"
      request.headers["Content-Type"].should eq "application/x-protobuf"
      request.headers["X-Prometheus-Remote-Write-Version"].should eq "0.1.0"
      request.headers["Authorization"].should eq "Bearer tok"
      decoded = decode_write_request(Prometheus::Push::Snappy.decode(request.body))
      decoded.map(&.[0]).should eq [[{"__name__", "hits_total"}]]
      decoded.first[1].first[0].should eq 4.0
    end
  end

  it "supports basic auth and batches" do
    with_receiver do |url, received|
      registry = Prometheus::Registry.new
      3.times { |i| registry.gauge("g#{i}", "g").set(i) }
      Prometheus::Push::RemoteWrite.new(url, batch_size: 2, basic_auth: {"u", "p"}).push(registry)
      received.size.should eq 2
      received.first.headers["Authorization"].should eq "Basic #{Base64.strict_encode("u:p")}"
    end
  end

  it "retries server errors with backoff" do
    with_receiver([503, 429, 200]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      Prometheus::Push::RemoteWrite.new(url, backoff: 1.millisecond).push(registry)
      received.size.should eq 3
    end
  end

  it "gives up after max_retries" do
    with_receiver([500]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      writer = Prometheus::Push::RemoteWrite.new(url, max_retries: 2, backoff: 1.millisecond)
      expect_raises(Prometheus::Error, /after 3 attempts/) { writer.push(registry) }
      received.size.should eq 3
    end
  end

  it "does not retry client errors" do
    with_receiver([400]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      expect_raises(Prometheus::Error, /answered 400/) { Prometheus::Push::RemoteWrite.new(url).push(registry) }
      received.size.should eq 1
    end
  end

  it "retries network errors" do
    registry = Prometheus::Registry.new
    registry.gauge("g", "g")
    writer = Prometheus::Push::RemoteWrite.new("http://127.0.0.1:1", max_retries: 1, backoff: 1.millisecond)
    expect_raises(Prometheus::Error, /after 2 attempts/) { writer.push(registry) }
  end

  it "pushes periodically and reports errors" do
    with_receiver([200, 500, 200]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      errors = [] of Exception
      writer = Prometheus::Push::RemoteWrite.new(url, max_retries: 0, on_error: ->(ex : Exception) { errors << ex; nil })
      writer.start(registry, 10.milliseconds)
      writer.start(registry, 10.milliseconds) # second start is a no-op
      sleep 150.milliseconds
      writer.stop
      received.size.should be >= 3
      errors.should_not be_empty
    end
  end

  it "can be stopped more than once and restarted" do
    with_receiver do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      writer = Prometheus::Push::RemoteWrite.new(url)
      writer.stop # not running
      writer.start(registry, 1.hour)
      finishes? { 2.times { writer.stop } }.should be_true
      received.size.should eq 1
      writer.start(registry, 1.hour)
      finishes? { writer.stop }.should be_true
      received.size.should eq 2
    end
  end

  it "can be stopped from the on_error callback" do
    with_receiver([500]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g")
      stopped = Channel(Nil).new(1)
      writers = [] of Prometheus::Push::RemoteWrite
      writers << Prometheus::Push::RemoteWrite.new(url, max_retries: 0, on_error: ->(_ex : Exception) do
        writers.first.stop
        stopped.send(nil)
      end)
      writers.first.start(registry, 1.millisecond)
      finishes? { stopped.receive }.should be_true
      sleep 20.milliseconds
      received.size.should eq 1
    end
  end

  it "validates its arguments" do
    expect_raises(ArgumentError) { Prometheus::Push::RemoteWrite.new("ftp://x") }
    expect_raises(ArgumentError) { Prometheus::Push::RemoteWrite.new("http://x", batch_size: 0) }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Push::RemoteWrite.new("http://x", external_labels: {"bad name" => "x"}) }
  end
end

describe Prometheus::Push::Pushgateway do
  it "builds group paths with encoding" do
    gateway = Prometheus::Push::Pushgateway.new("http://pg:9091", job: "nightly", grouping: {"instance" => "db 1", "path" => "a/b", "empty" => ""})
    gateway.path.should eq "/metrics/job/nightly/instance/db%201/path@base64/YS9i/empty@base64/="
    Prometheus::Push::Pushgateway.new("http://pg:9091/prefix/", job: "j").path.should eq "/prefix/metrics/job/j"
  end

  it "pushes, adds and deletes" do
    with_receiver([200, 202, 202]) do |url, received|
      registry = Prometheus::Registry.new
      registry.gauge("g", "g").set(1)
      gateway = Prometheus::Push::Pushgateway.new(url, job: "j", bearer_token: "tok")
      gateway.push(registry)
      gateway.add(registry)
      gateway.delete
      received.map(&.method).should eq ["PUT", "POST", "DELETE"]
      received.each(&.path.should(eq("/metrics/job/j")))
      String.new(received.first.body).should contain "g 1"
      received.first.headers["Content-Type"].should eq Prometheus::Encoder::Text::CONTENT_TYPE
      received.first.headers["Authorization"].should eq "Bearer tok"
    end
  end

  it "uses basic auth and reports errors" do
    with_receiver([500]) do |url, received|
      gateway = Prometheus::Push::Pushgateway.new(url, job: "j", basic_auth: {"u", "p"})
      expect_raises(Prometheus::Error, /answered 500/) { gateway.delete }
      received.first.headers["Authorization"].should start_with "Basic "
    end
  end

  it "validates its arguments" do
    expect_raises(ArgumentError) { Prometheus::Push::Pushgateway.new("ftp://x", job: "j") }
    expect_raises(ArgumentError) { Prometheus::Push::Pushgateway.new("http://x", job: "") }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Push::Pushgateway.new("http://x", job: "j", grouping: {"1" => "x"}) }
  end
end
