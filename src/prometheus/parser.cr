require "./../prometheus"

module Prometheus
  # Raised for malformed exposition text or when a limit is exceeded.
  class ParseError < Error
    getter line : Int32

    def initialize(message : String, @line : Int32)
      super("line #{@line}: #{message}")
    end
  end

  # Streaming parser for the Prometheus text format 0.0.4 and the OpenMetrics
  # text format. It is hardened for untrusted input: line length and the number
  # of series are bounded and names are validated.
  #
  # ```
  # families = Prometheus::Parser.new.parse(text)
  # ```
  #
  # Notes: `_created` series land in `MetricFamily#created`, `# UNIT` in
  # `MetricFamily#unit`; OpenMetrics exemplars are dropped; in OpenMetrics mode
  # timestamps (seconds) are converted to milliseconds.
  class Parser
    DEFAULT_MAX_LINE_BYTES = 1 << 20
    DEFAULT_MAX_SERIES     = 1_000_000

    TYPES = {
      "counter"        => MetricType::Counter,
      "gauge"          => MetricType::Gauge,
      "histogram"      => MetricType::Histogram,
      "summary"        => MetricType::Summary,
      "untyped"        => MetricType::Untyped,
      "unknown"        => MetricType::Untyped,
      "info"           => MetricType::Info,
      "stateset"       => MetricType::StateSet,
      "gaugehistogram" => MetricType::Histogram,
    }

    def initialize(@openmetrics : Bool = false, @max_line_bytes : Int32 = DEFAULT_MAX_LINE_BYTES,
                   @max_series : Int32 = DEFAULT_MAX_SERIES)
    end

    def parse(text : String) : Array(MetricFamily)
      parse(IO::Memory.new(text))
    end

    def parse(io : IO) : Array(MetricFamily)
      state = State.new
      lineno = 0
      while line = io.gets('\n', @max_line_bytes + 1, chomp: true)
        lineno += 1
        raise ParseError.new("line exceeds #{@max_line_bytes} bytes", lineno) if line.bytesize > @max_line_bytes
        raise ParseError.new("content after # EOF", lineno) if state.eof? && !line.blank?
        parse_line(line.chomp('\r'), lineno, state)
      end
      state.families.values
    end

    # Mutable parse state for one document.
    private class State
      getter families = {} of String => MetricFamily
      getter aliases = {} of String => String
      getter pending_help = {} of String => String
      getter pending_unit = {} of String => String
      property current : MetricFamily?
      property series = 0
      property? eof = false
    end

    private def parse_line(line : String, lineno : Int32, state : State) : Nil
      return if line.blank?
      if line.starts_with?('#')
        parse_comment(line, lineno, state)
      else
        parse_sample(line, lineno, state)
      end
    end

    private def parse_comment(line : String, lineno : Int32, state : State) : Nil
      if line == "# EOF"
        state.eof = true if @openmetrics
        return
      end
      if rest = line.lchop?("# HELP ")
        name, help = split_word(rest)
        state.pending_help[name] = unescape(help, lineno, quotes: @openmetrics)
        if family = state.families[state.aliases[name]? || name]?
          family.help = state.pending_help[name]
        end
      elsif rest = line.lchop?("# UNIT ")
        name, unit = split_word(rest)
        unit = unit.strip
        state.pending_unit[name] = unit
        if family = state.families[state.aliases[name]? || name]?
          family.unit = unit unless unit.empty?
        end
      elsif rest = line.lchop?("# TYPE ")
        name, type_name = split_word(rest)
        type = TYPES[type_name.strip]? || raise ParseError.new("unknown metric type #{type_name.inspect}", lineno)
        declare(name, type, lineno, state)
      end
    end

    private def declare(name : String, type : MetricType, lineno : Int32, state : State) : Nil
      raise ParseError.new("invalid metric name #{name.inspect}", lineno) unless Names.valid_metric_name?(name)
      full = case type
             # Only OpenMetrics declares counters without their `_total` suffix; in
             # the text format the name is literal and need not have the suffix.
             when .counter? then !@openmetrics || name.ends_with?("_total") ? name : "#{name}_total"
             when .info?    then name.ends_with?("_info") ? name : "#{name}_info"
             else                name
             end
      raise ParseError.new("second TYPE line for #{name}", lineno) if state.families.has_key?(full)
      family = MetricFamily.new(full, state.pending_help[name]? || "", type, unit: state.pending_unit[name]?.try { |unit| unit.empty? ? nil : unit })
      state.families[full] = family
      state.aliases[name] = full
      state.current = family
    end

    private def parse_sample(line : String, lineno : Int32, state : State) : Nil
      scanner = Scanner.new(line, lineno)
      name = scanner.read_name(colon: true)
      raise ParseError.new("invalid metric name #{name.inspect}", lineno) unless Names.valid_metric_name?(name)
      labels = LabelPairs.new
      scanner.skip_space
      if scanner.peek == '{'.ord
        scanner.advance
        read_labels(scanner, labels, lineno)
        scanner.skip_space
      end
      value = parse_float(scanner.read_token, lineno)
      timestamp = nil
      scanner.skip_space
      unless scanner.eof? || (@openmetrics && scanner.peek == '#'.ord)
        timestamp = parse_timestamp(scanner.read_token, lineno)
        scanner.skip_space
      end
      unless scanner.eof? || (@openmetrics && scanner.peek == '#'.ord)
        raise ParseError.new("unexpected trailing content", lineno)
      end
      if name.ends_with?("_created") && (owner = created_owner(name, state))
        owner.created << Sample.new(name, value, labels, timestamp)
        return
      end
      state.series += 1
      raise ParseError.new("more than #{@max_series} series", lineno) if state.series > @max_series
      family_for(name, state).add(name, value, labels, timestamp)
    end

    # The counter, histogram or summary family a `_created` series belongs to.
    private def created_owner(name : String, state : State) : MetricFamily?
      base = name.rchop("_created")
      if (family = state.families["#{base}_total"]?) && family.type.counter?
        family
      elsif (family = state.families[base]?) && (family.type.histogram? || family.type.summary?)
        family
      end
    end

    private def read_labels(scanner : Scanner, labels : LabelPairs, lineno : Int32) : Nil
      loop do
        scanner.skip_space
        if scanner.peek == '}'.ord
          scanner.advance
          return
        end
        label = scanner.read_name(colon: false)
        raise ParseError.new("invalid label name #{label.inspect}", lineno) unless Names.valid_label_name?(label) || label == "__name__"
        scanner.skip_space
        scanner.expect('='.ord, "=")
        scanner.skip_space
        scanner.expect('"'.ord, "\"")
        labels << {label, scanner.read_quoted}
        scanner.skip_space
        case scanner.peek
        when ','.ord then scanner.advance
        when '}'.ord then next
        else              raise ParseError.new("expected , or } after label value", lineno)
        end
      end
    end

    private def family_for(name : String, state : State) : MetricFamily
      if (current = state.current) && member?(current, name)
        return current
      end
      if known = state.families[name]?
        return known
      end
      {"_bucket", "_sum", "_count"}.each do |suffix|
        next unless base = name.rchop?(suffix)
        return known if (known = state.families[base]?) && member?(known, name)
      end
      state.families[name] = MetricFamily.new(name, state.pending_help[name]? || "", MetricType::Untyped).tap do |family|
        state.current = family
      end
    end

    # Whether a sample called `name` belongs to `family`.
    private def member?(family : MetricFamily, name : String) : Bool
      return true if name == family.name
      case family.type
      when .histogram?
        name == "#{family.name}_bucket" || name == "#{family.name}_sum" || name == "#{family.name}_count"
      when .summary?
        name == "#{family.name}_sum" || name == "#{family.name}_count"
      else
        false
      end
    end

    private def parse_float(token : String, lineno : Int32) : Float64
      case token
      when "NaN", "nan"                 then Float64::NAN
      when "+Inf", "Inf", "+inf", "inf" then Float64::INFINITY
      when "-Inf", "-inf"               then -Float64::INFINITY
      else
        token.to_f64?(whitespace: false) || raise ParseError.new("invalid value #{token.inspect}", lineno)
      end
    end

    private def parse_timestamp(token : String, lineno : Int32) : Int64
      if @openmetrics
        seconds = token.to_f64?(whitespace: false) || raise ParseError.new("invalid timestamp #{token.inspect}", lineno)
        millis = (seconds * 1000).round
        raise ParseError.new("timestamp out of range #{token.inspect}", lineno) unless millis.abs < Int64::MAX.to_f64
        millis.to_i64
      else
        token.to_i64?(whitespace: false) || raise ParseError.new("invalid timestamp #{token.inspect}", lineno)
      end
    end

    private def split_word(text : String) : {String, String}
      if index = text.index(' ')
        {text[0...index], text[(index + 1)..]}
      else
        {text, ""}
      end
    end

    private def unescape(text : String, lineno : Int32, quotes : Bool) : String
      return text unless text.includes?('\\')
      String.build do |io|
        escaped = false
        text.each_char do |char|
          if escaped
            case char
            when '\\' then io << '\\'
            when 'n'  then io << '\n'
            when '"'  then quotes ? io << '"' : (io << "\\\"")
            else           io << '\\' << char
            end
            escaped = false
          elsif char == '\\'
            escaped = true
          else
            io << char
          end
        end
      end
    end

    # Byte-oriented cursor over one sample line.
    private class Scanner
      @bytes : Bytes
      @i = 0

      def initialize(line : String, @lineno : Int32)
        @bytes = line.to_slice
      end

      def eof? : Bool
        @i >= @bytes.size
      end

      def peek : UInt8?
        @bytes[@i]?
      end

      def advance : Nil
        @i += 1
      end

      def skip_space : Nil
        while (b = @bytes[@i]?) && (b == ' '.ord || b == '\t'.ord)
          @i += 1
        end
      end

      def expect(byte : Int32, display : String) : Nil
        raise ParseError.new("expected #{display}", @lineno) unless @bytes[@i]? == byte
        @i += 1
      end

      def read_name(colon : Bool) : String
        start = @i
        while (b = @bytes[@i]?) && name_byte?(b, colon)
          @i += 1
        end
        raise ParseError.new("expected a name", @lineno) if @i == start
        String.new(@bytes[start...@i])
      end

      # Reads up to the next whitespace.
      def read_token : String
        start = @i
        while (b = @bytes[@i]?) && b != ' '.ord && b != '\t'.ord
          @i += 1
        end
        raise ParseError.new("missing value", @lineno) if @i == start
        String.new(@bytes[start...@i])
      end

      # Reads a label value after the opening quote, consuming the closing one.
      def read_quoted : String
        io = IO::Memory.new
        loop do
          b = @bytes[@i]? || raise ParseError.new("unterminated label value", @lineno)
          @i += 1
          case b
          when '"'.ord
            return io.to_s
          when '\\'.ord
            escaped = @bytes[@i]? || raise ParseError.new("unterminated label value", @lineno)
            @i += 1
            case escaped
            when 'n'.ord  then io.write_byte('\n'.ord.to_u8)
            when '"'.ord  then io.write_byte('"'.ord.to_u8)
            when '\\'.ord then io.write_byte('\\'.ord.to_u8)
            else
              io.write_byte('\\'.ord.to_u8)
              io.write_byte(escaped)
            end
          else
            io.write_byte(b)
          end
        end
      end

      private def name_byte?(b : UInt8, colon : Bool) : Bool
        (b >= 'a'.ord && b <= 'z'.ord) || (b >= 'A'.ord && b <= 'Z'.ord) ||
          (b >= '0'.ord && b <= '9'.ord) || b == '_'.ord || (colon && b == ':'.ord)
      end
    end
  end
end
