module Prometheus
  module Encoder
    # OpenMetrics 1.0 text format. Differences to `Text`: counter and info
    # family names omit their `_total`/`_info` suffix, `Untyped` becomes
    # `unknown`, `Info` and `StateSet` keep their native types, timestamps are
    # in seconds and the stream ends with `# EOF`.
    module OpenMetrics
      CONTENT_TYPE = "application/openmetrics-text; version=1.0.0; charset=utf-8"

      def self.encode(families : Array(MetricFamily)) : String
        String.build { |io| encode(families, io) }
      end

      def self.encode(families : Array(MetricFamily), io : IO) : Nil
        families.each { |family| write_family(family, io) }
        io << "# EOF\n"
      end

      # Family name as it appears in `# TYPE`/`# HELP` lines.
      def self.family_name(family : MetricFamily) : String
        case family.type
        when .counter? then family.name.rchop("_total")
        when .info?    then family.name.rchop("_info")
        else                family.name
        end
      end

      protected def self.write_family(family : MetricFamily, io : IO) : Nil
        name = family_name(family)
        io << "# TYPE " << name << ' ' << family.type.openmetrics_name << '\n'
        if unit = family.unit
          io << "# UNIT " << name << ' ' << unit << '\n'
        end
        unless family.help.empty?
          io << "# HELP " << name << ' '
          Names.write_help(io, family.help, quotes: true)
          io << '\n'
        end
        write_samples(family, io)
      end

      # Samples of one metric (label set) must not be interleaved with others,
      # so each `_created` sample follows the last sample of its metric.
      private def self.write_samples(family : MetricFamily, io : IO) : Nil
        created = family.created.group_by(&.labels)
        previous = nil
        family.samples.each do |sample|
          unless created.empty?
            labels = metric_labels(family, sample)
            write_created(created.delete(previous), io) if previous && previous != labels
            previous = labels
          end
          Text.write_sample(sample, io, timestamp_seconds: true)
        end
        created.each_value { |samples| write_created(samples, io) }
      end

      private def self.write_created(samples : Array(Sample)?, io : IO) : Nil
        samples.try &.each { |sample| Text.write_sample(sample, io, timestamp_seconds: true) }
      end

      # The labels identifying the metric, without those added per sample.
      private def self.metric_labels(family : MetricFamily, sample : Sample) : LabelPairs
        case family.type
        when .histogram? then sample.labels.reject { |name, _| name == "le" }
        when .summary?   then sample.labels.reject { |name, _| name == "quantile" }
        else                  sample.labels
        end
      end
    end
  end
end
