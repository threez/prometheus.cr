require "./../prometheus"

module Prometheus
  # Standard `process_*` metrics, named like those of the official client
  # libraries so existing dashboards keep working.
  #
  # | Metric | Platforms |
  # |---|---|
  # | `process_cpu_seconds_total` | all (`Process.times`) |
  # | `process_start_time_seconds` | all (exact on Linux, library load time elsewhere) |
  # | `process_resident_memory_bytes`, `process_virtual_memory_bytes` | Linux (`/proc/self/status`) |
  # | `process_max_resident_memory_bytes` | other Unix (`getrusage`, peak RSS) |
  # | `process_open_fds` | Linux, macOS |
  # | `process_max_fds` | Unix (`getrlimit`) |
  class ProcessCollector
    include Collector

    LOADED_AT = Time.utc

    NAMES = [
      "process_cpu_seconds_total",
      "process_start_time_seconds",
      "process_resident_memory_bytes",
      "process_virtual_memory_bytes",
      "process_max_resident_memory_bytes",
      "process_open_fds",
      "process_max_fds",
    ]

    def family_names : Array(String)
      NAMES.dup
    end

    # Parses `/proc/<pid>/status` content into `{rss_bytes, vsize_bytes}`.
    def self.parse_proc_status(text : String) : {Float64?, Float64?}
      rss = vsize = nil
      text.each_line do |line|
        if line.starts_with?("VmRSS:")
          rss = kb_to_bytes(line)
        elsif line.starts_with?("VmSize:")
          vsize = kb_to_bytes(line)
        end
      end
      {rss, vsize}
    end

    private def self.kb_to_bytes(line : String) : Float64?
      value = line.split(':', 2)[1]?.try(&.strip.split(' ').first?.try(&.to_i64?))
      value.try { |v| v.to_f64 * 1024 }
    end

    # Parses field 22 (`starttime`, in clock ticks since boot) of
    # `/proc/<pid>/stat`. The command name may contain spaces and parentheses,
    # so fields are counted after the last `)`.
    def self.parse_proc_stat_start_ticks(text : String) : Int64?
      close = text.rindex(')')
      return unless close
      fields = text[(close + 1)..].split(' ', remove_empty: true)
      # fields[0] is field 3 (state), so starttime (22) is fields[19].
      fields[19]?.try(&.to_i64?)
    end

    # Parses the `btime` line (boot time, unix seconds) of `/proc/stat`.
    def self.parse_boot_time(text : String) : Int64?
      text.each_line do |line|
        return line.split(' ', remove_empty: true)[1]?.try(&.to_i64?) if line.starts_with?("btime ")
      end
    end

    def collect : Array(MetricFamily)
      families = [] of MetricFamily
      times = ::Process.times
      families << gauge_or_counter("process_cpu_seconds_total", "Total user and system CPU time in seconds.",
        times.utime + times.stime, MetricType::Counter)
      families << gauge_or_counter("process_start_time_seconds", "Start time of the process since the unix epoch in seconds.",
        start_time, MetricType::Gauge)
      {% if flag?(:linux) %}
        if status = read_file("/proc/self/status")
          rss, vsize = ProcessCollector.parse_proc_status(status)
          rss.try { |v| families << gauge_or_counter("process_resident_memory_bytes", "Resident memory size in bytes.", v, MetricType::Gauge) }
          vsize.try { |v| families << gauge_or_counter("process_virtual_memory_bytes", "Virtual memory size in bytes.", v, MetricType::Gauge) }
        end
      {% elsif flag?(:unix) %}
        LibC.getrusage(LibC::RUSAGE_SELF, out usage)
        scale = {{ flag?(:darwin) ? 1.0 : 1024.0 }} # ru_maxrss: bytes on macOS, kilobytes elsewhere
        families << gauge_or_counter("process_max_resident_memory_bytes", "Peak resident memory size in bytes.",
          usage.ru_maxrss.to_f64 * scale, MetricType::Gauge)
      {% end %}
      {% if flag?(:linux) || flag?(:darwin) %}
        if (fds = open_fds)
          families << gauge_or_counter("process_open_fds", "Number of open file descriptors.", fds.to_f64, MetricType::Gauge)
        end
      {% end %}
      {% if flag?(:unix) %}
        if LibC.getrlimit(LibC::RLIMIT_NOFILE, out limit) == 0
          soft = limit.rlim_cur.to_u64!
          value = soft >= (1_u64 << 63) - 1 ? Float64::INFINITY : soft.to_f64
          families << gauge_or_counter("process_max_fds", "Maximum number of open file descriptors.", value, MetricType::Gauge)
        end
      {% end %}
      families
    end

    private def gauge_or_counter(name : String, help : String, value : Float64, type : MetricType) : MetricFamily
      MetricFamily.new(name, help, type).add(name, value)
    end

    private def read_file(path : String) : String?
      File.read(path)
    rescue File::Error
      nil
    end

    private def start_time : Float64
      {% if flag?(:linux) %}
        if (stat = read_file("/proc/self/stat")) && (sys = read_file("/proc/stat"))
          ticks = ProcessCollector.parse_proc_stat_start_ticks(stat)
          boot = ProcessCollector.parse_boot_time(sys)
          # CLK_TCK is 100 on all Linux platforms Crystal supports.
          return boot.to_f64 + ticks.to_f64 / 100.0 if ticks && boot
        end
      {% end %}
      LOADED_AT.to_unix_ms / 1000.0
    end

    private def open_fds : Int32?
      count = 0
      Dir.each_child(Dir.exists?("/proc/self/fd") ? "/proc/self/fd" : "/dev/fd") { count += 1 }
      count
    rescue File::Error
      nil
    end
  end

  # Registers the `ProcessCollector` on `registry`.
  def self.register_process(registry : Registry = Registry.default) : ProcessCollector
    registry.register ProcessCollector.new
  end
end
