module Prometheus
  # Name validation, escaping and number formatting shared by the encoders.
  module Names
    METRIC_NAME = /\A[a-zA-Z_:][a-zA-Z0-9_:]*\z/
    LABEL_NAME  = /\A[a-zA-Z_][a-zA-Z0-9_]*\z/

    def self.valid_metric_name?(name : String) : Bool
      name.valid_encoding? && METRIC_NAME.matches?(name)
    end

    # Label names starting with `__` are reserved for internal use.
    def self.valid_label_name?(name : String) : Bool
      name.valid_encoding? && LABEL_NAME.matches?(name) && !name.starts_with?("__")
    end

    def self.validate_metric_name!(name : String) : String
      raise InvalidNameError.new("invalid metric name #{name.inspect}") unless valid_metric_name?(name)
      name
    end

    def self.validate_label_name!(name : String) : String
      raise InvalidNameError.new("invalid label name #{name.inspect}") unless valid_label_name?(name)
      name
    end

    # Escapes `\` and newline (HELP text). OpenMetrics also requires *quotes*
    # to be escaped, the text format does not allow it.
    def self.write_help(io : IO, text : String, quotes : Bool = false) : Nil
      return write_label_value(io, text) if quotes
      text.each_char do |char|
        case char
        when '\\' then io << "\\\\"
        when '\n' then io << "\\n"
        else           io << char
        end
      end
    end

    # Escapes `\`, `"` and newline (label values).
    def self.write_label_value(io : IO, text : String) : Nil
      text.each_char do |char|
        case char
        when '\\' then io << "\\\\"
        when '"'  then io << "\\\""
        when '\n' then io << "\\n"
        else           io << char
        end
      end
    end

    # Writes a sample value: `NaN`, `+Inf`, `-Inf`, integers without a
    # fraction, otherwise the shortest round-trip representation.
    def self.write_value(io : IO, value : Float64) : Nil
      if value.nan?
        io << "NaN"
      elsif value.infinite?
        io << (value > 0 ? "+Inf" : "-Inf")
      elsif value == value.trunc && value.abs < 1e15
        io << value.to_i64
      else
        io << value
      end
    end

    def self.format_value(value : Float64) : String
      String.build { |io| write_value(io, value) }
    end

    # Validates constant labels and returns them as label pairs. Names must be
    # valid label names and must not collide with `taken` (variable or
    # reserved label names).
    def self.validate_const_labels!(labels : Hash(String, String), taken : Array(String) = [] of String) : LabelPairs
      labels.map do |name, value|
        validate_label_name!(name)
        raise InvalidNameError.new("constant label #{name.inspect} collides with a variable or reserved label") if taken.includes?(name)
        {name, value}
      end
    end

    # Validates an OpenMetrics unit: `[a-zA-Z0-9_]+`, and the family name
    # (without `_total`) must end in `_<unit>`.
    def self.validate_unit!(unit : String, family_name : String) : String
      raise InvalidNameError.new("invalid unit #{unit.inspect}") unless unit.matches?(/\A[a-zA-Z0-9_]+\z/)
      unless family_name == unit || family_name.ends_with?("_#{unit}")
        raise InvalidNameError.new("metric name #{family_name.inspect} must end with its unit _#{unit}")
      end
      unit
    end
  end
end
