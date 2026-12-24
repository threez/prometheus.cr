require "../spec_helper"

describe Prometheus::ProcessCollector do
  it "reports CPU time, start time and fd limits" do
    registry = Prometheus::Registry.new
    Prometheus.register_process(registry)
    families = registry.gather
    sample_value!(families, "process_cpu_seconds_total").should be >= 0
    sample_value!(families, "process_start_time_seconds").should be > 1_600_000_000
    {% if flag?(:unix) %}
      sample_value!(families, "process_max_fds").should be > 0
    {% end %}
    {% if flag?(:linux) %}
      sample_value!(families, "process_resident_memory_bytes").should be > 0
      sample_value!(families, "process_open_fds").should be >= 3
    {% end %}
  end

  it "only emits declared families" do
    collector = Prometheus::ProcessCollector.new
    (collector.collect.map(&.name) - collector.family_names).should be_empty
  end

  it "parses /proc/self/status" do
    text = "Name:\tcrystal\nVmSize:\t  2048 kB\nVmRSS:\t  512 kB\nThreads:\t1\n"
    Prometheus::ProcessCollector.parse_proc_status(text).should eq({512.0 * 1024, 2048.0 * 1024})
    Prometheus::ProcessCollector.parse_proc_status("Name: x\n").should eq({nil, nil})
    Prometheus::ProcessCollector.parse_proc_status("VmRSS:\n").should eq({nil, nil})
  end

  it "parses /proc/self/stat even with odd command names" do
    stat = "123 (my (weird) app) S 1 123 123 0 -1 4194560 100 0 0 0 5 3 0 0 20 0 1 0 98765 1000 200 18446744073709551615"
    Prometheus::ProcessCollector.parse_proc_stat_start_ticks(stat).should eq 98765
    Prometheus::ProcessCollector.parse_proc_stat_start_ticks("garbage").should be_nil
  end

  it "parses the boot time" do
    Prometheus::ProcessCollector.parse_boot_time("cpu  1 2 3\nbtime 1700000000\nprocesses 5\n").should eq 1_700_000_000
    Prometheus::ProcessCollector.parse_boot_time("cpu 1\n").should be_nil
  end
end
