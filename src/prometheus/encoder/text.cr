module Prometheus
  module Encoder
    # Prometheus text exposition format 0.0.4.
    module Text
      CONTENT_TYPE = "text/plain; version=0.0.4; charset=utf-8"

      def self.encode(families : Array(MetricFamily)) : String
        String.build { |io| encode(families, io) }
      end

      def self.encode(families : Array(MetricFamily), io : IO) : Nil
        families.each { |family| write_family(family, io) }
      end

      protected def self.write_family(family : MetricFamily, io : IO) : Nil
        unless family.help.empty?
          io << "# HELP " << family.name << ' '
          Names.write_help(io, family.help)
          io << '\n'
        end
        io << "# TYPE " << family.name << ' ' << family.type.text_name << '\n'
        family.samples.each { |sample| write_sample(sample, io) }
      end

      def self.write_sample(sample : Sample, io : IO, timestamp_seconds : Bool = false) : Nil
        io << sample.name
        unless sample.labels.empty?
          io << '{'
          sample.labels.each_with_index do |(name, value), i|
            io << ',' if i > 0
            io << name << "=\""
            Names.write_label_value(io, value)
            io << '"'
          end
          io << '}'
        end
        io << ' '
        Names.write_value(io, sample.value)
        if ts = sample.timestamp
          if timestamp_seconds
            io << ' '
            io << '-' if ts < 0
            io << ts.tdiv(1000).abs << '.' << ts.remainder(1000).abs.to_s.rjust(3, '0')
          else
            io << ' ' << ts
          end
        end
        io << '\n'
      end
    end
  end
end
