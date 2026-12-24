module Prometheus
  module Push
    # Minimal protobuf encoder for the Prometheus remote write 1.0 messages:
    #
    # ```protobuf
    # message WriteRequest { repeated TimeSeries timeseries = 1; }
    # message TimeSeries   { repeated Label labels = 1; repeated Sample samples = 2; }
    # message Label        { string name = 1; string value = 2; }
    # message Sample       { double value = 1; int64 timestamp = 2; }
    # ```
    module Protobuf
      # One series: sorted labels (including `__name__`) and samples.
      struct Series
        getter labels : Array({String, String})
        getter samples : Array({Float64, Int64})

        def initialize(@labels, @samples)
        end
      end

      def self.encode_write_request(series : Array(Series)) : Bytes
        io = IO::Memory.new
        series.each do |entry|
          write_message(io, 1, encode_series(entry))
        end
        io.to_slice
      end

      def self.encode_series(series : Series) : Bytes
        io = IO::Memory.new
        series.labels.each do |name, value|
          label = IO::Memory.new
          write_string(label, 1, name)
          write_string(label, 2, value)
          write_message(io, 1, label.to_slice)
        end
        series.samples.each do |value, timestamp|
          sample = IO::Memory.new
          write_double(sample, 1, value)
          write_int64(sample, 2, timestamp)
          write_message(io, 2, sample.to_slice)
        end
        io.to_slice
      end

      def self.write_varint(io : IO, value : UInt64) : Nil
        while value >= 0x80
          io.write_byte(((value & 0x7f) | 0x80).to_u8)
          value >>= 7
        end
        io.write_byte(value.to_u8)
      end

      private def self.write_tag(io : IO, field : Int32, wire_type : Int32) : Nil
        write_varint(io, ((field << 3) | wire_type).to_u64)
      end

      private def self.write_message(io : IO, field : Int32, bytes : Bytes) : Nil
        write_tag(io, field, 2)
        write_varint(io, bytes.size.to_u64)
        io.write(bytes)
      end

      private def self.write_string(io : IO, field : Int32, value : String) : Nil
        write_tag(io, field, 2)
        write_varint(io, value.bytesize.to_u64)
        io << value
      end

      private def self.write_double(io : IO, field : Int32, value : Float64) : Nil
        write_tag(io, field, 1)
        io.write_bytes(value, IO::ByteFormat::LittleEndian)
      end

      private def self.write_int64(io : IO, field : Int32, value : Int64) : Nil
        write_tag(io, field, 0)
        write_varint(io, value.to_u64!)
      end
    end
  end
end
