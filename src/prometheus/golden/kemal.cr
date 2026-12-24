require "kemal"
require "./../golden"

module Prometheus
  module Golden
    class Handler
      # Golden signals middleware for Kemal. The `route` label is the route
      # template Kemal matched (`/users/:id`), so cardinality stays bounded;
      # requests Kemal did not route (404, static files) are recorded as `other`.
      #
      # ```
      # require "kemal"
      # require "prometheus/golden/kemal"
      #
      # service = Prometheus::Golden::Service.new("api")
      # add_handler Prometheus::Golden::Handler.kemal(service)
      #
      # get "/users/:id" { |env| env.params.url["id"] }
      # Kemal.run
      # ```
      #
      # Add the handler before the routes are served; `add_handler` places it
      # ahead of Kemal's router, so exceptions raised by routes are counted.
      def self.kemal(service : Service) : Handler
        new(service) { |context| context.route_found? ? context.route.path : nil }
      end
    end
  end
end
