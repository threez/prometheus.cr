require "mux"
require "./../golden"

module Prometheus
  module Golden
    class Handler
      # Golden signals middleware for `Mux::Router` (`threez/mux.cr` >= 0.2.0).
      # The `route` label is the route template Mux matched (`/users/:id`), so
      # cardinality stays bounded; requests Mux did not route are recorded as
      # `other`.
      #
      # ```
      # require "mux"
      # require "prometheus/golden/mux"
      #
      # service = Prometheus::Golden::Service.new("api")
      # router = Mux::Router.new
      # router.get("/users/:id") { |context| show_user(context) }
      #
      # server = HTTP::Server.new([Prometheus::Golden::Handler.mux(service), router])
      # ```
      #
      # Put the handler in front of the router; routes need no changes, and
      # exceptions they raise are counted.
      def self.mux(service : Service) : Handler
        new(service, &.request.route_pattern)
      end
    end
  end
end
