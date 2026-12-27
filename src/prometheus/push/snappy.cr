module Prometheus
  module Push
    # Snappy *block* format (as used by Prometheus remote write), implemented
    # without native dependencies.
    #
    # `encode` emits a single literal run: always valid snappy, never smaller
    # than the input. Metric payloads are small and scrapes are batched, so the
    # simplicity wins over compression ratio; `decode` supports the complete
    # format (literals and all copy types) so it can verify third party data.
    module Snappy
      class Error < Prometheus::Error; end

      # Upper bound for decoded size to avoid memory exhaustion by crafted input.
      MAX_DECODED_SIZE = 64_u64 * 1024 * 1024

      def self.encode(data : Bytes) : Bytes
        io = IO::Memory.new(data.size + 16)
        write_varint(io, data.size.to_u64)
        unless data.empty?
          len = data.size - 1
          if len < 60
            io.write_byte((len << 2).to_u8)
          else
            bytes = len < 0x100 ? 1 : len < 0x10000 ? 2 : len < 0x1000000 ? 3 : 4
            io.write_byte(((59 + bytes) << 2).to_u8)
            bytes.times { |i| io.write_byte(((len >> (8 * i)) & 0xff).to_u8) }
          end
          io.write(data)
        end
        io.to_slice
      end

      def self.decode(data : Bytes, max_size : UInt64 = MAX_DECODED_SIZE) : Bytes
        pos = 0
        size, pos = read_varint(data, pos)
        raise Error.new("decoded size #{size} exceeds limit #{max_size}") if size > max_size
        output = Bytes.new(size)
        written = 0
        while pos < data.size
          tag = data[pos]
          pos += 1
          case tag & 0x03
          when 0 # literal
            length = (tag >> 2).to_i64
            if length >= 60
              extra = length.to_i - 59
              raise Error.new("truncated literal length") if pos + extra > data.size
              length = 0_i64
              extra.times { |i| length |= data[pos + i].to_i64 << (8 * i) }
              pos += extra
            end
            length += 1
            raise Error.new("literal overruns input") if length > data.size - pos
            raise Error.new("literal overruns output") if length > output.size - written
            len = length.to_i
            data[pos, len].copy_to(output + written)
            pos += len
            written += len
          else # copy with 1, 2 or 4 byte offset
            len, offset, pos = read_copy(tag, data, pos)
            raise Error.new("invalid copy offset") if offset == 0 || offset > written
            raise Error.new("copy overruns output") if written + len > output.size
            len.times do # byte by byte: copies may overlap their own output
              output[written] = output[written - offset]
              written += 1
            end
          end
        end
        raise Error.new("decoded #{written} bytes, expected #{size}") unless written == output.size
        output
      end

      private def self.read_copy(tag : UInt8, data : Bytes, pos : Int32) : {Int32, Int32, Int32}
        case tag & 0x03
        when 1
          raise Error.new("truncated copy") if pos + 1 > data.size
          {4 + ((tag >> 2) & 0x07).to_i, ((tag.to_i >> 5) << 8) | data[pos].to_i, pos + 1}
        when 2
          raise Error.new("truncated copy") if pos + 2 > data.size
          {1 + (tag >> 2).to_i, data[pos].to_i | (data[pos + 1].to_i << 8), pos + 2}
        else
          raise Error.new("truncated copy") if pos + 4 > data.size
          offset = data[pos].to_u32 | (data[pos + 1].to_u32 << 8) | (data[pos + 2].to_u32 << 16) | (data[pos + 3].to_u32 << 24)
          raise Error.new("invalid copy offset") if offset > Int32::MAX
          {1 + (tag >> 2).to_i, offset.to_i, pos + 4}
        end
      end

      private def self.write_varint(io : IO, value : UInt64) : Nil
        while value >= 0x80
          io.write_byte(((value & 0x7f) | 0x80).to_u8)
          value >>= 7
        end
        io.write_byte(value.to_u8)
      end

      private def self.read_varint(data : Bytes, pos : Int32) : {UInt64, Int32}
        result = 0_u64
        shift = 0
        loop do
          raise Error.new("truncated varint") if pos >= data.size || shift > 63
          byte = data[pos]
          pos += 1
          result |= (byte & 0x7f).to_u64 << shift
          return {result, pos} if byte < 0x80
          shift += 7
        end
      end
    end
  end
end
