module Prometheus
  # A set of boolean states, e.g. feature flags or a lifecycle phase. Each state
  # is exposed as a series labelled with the metric name and valued 0 or 1.
  class StateSet
    include Collector

    getter name : String
    getter help : String
    getter states : Array(String)

    def initialize(name : String, @help : String, @states : Array(String))
      # The name is also used as a label name, which must not contain colons.
      @name = Names.validate_label_name!(name)
      raise ArgumentError.new("a state set needs at least one state") if @states.empty?
      raise ArgumentError.new("duplicate states") if @states.uniq.size != @states.size
      @values = Hash(String, Bool).new(false)
      @mutex = Mutex.new
    end

    def set(state : String, on : Bool = true) : Nil
      raise ArgumentError.new("unknown state #{state.inspect}") unless @states.includes?(state)
      @mutex.synchronize { @values[state] = on }
    end

    # Turns exactly `state` on and all others off (an enum-like state).
    def only(state : String) : Nil
      raise ArgumentError.new("unknown state #{state.inspect}") unless @states.includes?(state)
      @mutex.synchronize do
        @states.each { |name| @values[name] = (name == state) }
      end
    end

    def family_names : Array(String)
      [@name]
    end

    def collect : Array(MetricFamily)
      values = @mutex.synchronize { @values.dup }
      family = MetricFamily.new(@name, @help, MetricType::StateSet)
      @states.each do |state|
        family.add(@name, values[state] ? 1.0 : 0.0, [{@name, state}])
      end
      [family]
    end
  end
end
