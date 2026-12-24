module Prometheus
  # Base class of all errors raised by this shard.
  class Error < Exception; end

  # Raised when a metric or label name violates the Prometheus naming rules.
  class InvalidNameError < Error; end

  # Raised when registering a collector whose metric family name is taken.
  class DuplicateError < Error; end
end
