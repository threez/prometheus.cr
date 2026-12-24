module Prometheus
  # Lock-free 64-bit float stored as bits in an `Atomic(Int64)`.
  # (A class, because `Atomic` is a struct and would be copied in arrays.)
  class AtomicFloat
    def initialize(value : Float64 = 0.0)
      @bits = Atomic(Int64).new(value.unsafe_as(Int64))
    end

    def get : Float64
      @bits.get.unsafe_as(Float64)
    end

    def set(value : Float64) : Nil
      @bits.set(value.unsafe_as(Int64))
    end

    # Adds `delta` with a compare-and-swap loop.
    def add(delta : Float64) : Nil
      loop do
        old = @bits.get
        _, ok = @bits.compare_and_set(old, (old.unsafe_as(Float64) + delta).unsafe_as(Int64))
        break if ok
      end
    end
  end

  # Lock-free 64-bit integer counter cell.
  class AtomicCount
    def initialize(value : Int64 = 0_i64)
      @value = Atomic(Int64).new(value)
    end

    def get : Int64
      @value.get
    end

    def add(delta : Int64 = 1_i64) : Nil
      @value.add(delta, :relaxed)
    end
  end
end
