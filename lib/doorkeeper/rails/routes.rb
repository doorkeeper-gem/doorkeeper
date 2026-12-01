# frozen_string_literal: true

require "doorkeeper/rails/routes/mapping"
require "doorkeeper/rails/routes/mapper"
require "doorkeeper/rails/routes/abstract_router"
require "doorkeeper/rails/routes/registry"

module Doorkeeper
  module Rails
    class Routes # :nodoc:
      module Helper
        def use_doorkeeper(options = {}, &block)
          Doorkeeper::Rails::Routes.new(self, &block).generate_routes!(options)
        end
      end

      include AbstractRouter
      extend Registry

      mattr_reader :mapping do
        {}
      end

      def self.install!
        ActionDispatch::Routing::Mapper.include Doorkeeper::Rails::Routes::Helper

        registered_routes.each(&:install!)
      end

      def initialize(routes, mapper = Mapper.new, &block)
        super
      end

      def generate_routes!(options)
        routes.scope options[:scope] || "oauth", as: "oauth" do
          map_route(:authorizations, :authorization_routes)
          map_route(:tokens, :token_routes)
          map_route(:tokens, :revoke_routes)
          map_route(:tokens, :introspect_routes) if introspection_routes?
          map_route(:pushed_authorization_requests, :pushed_authorization_request_routes) if pushed_authorization_routes?
          map_route(:applications, :application_routes)
          map_route(:authorized_applications, :authorized_applications_routes)
          map_route(:token_info, :token_info_routes)
        end

        map_route(:metadata, :metadata_routes)
      end

      private

      def metadata_routes(mapping)
        routes.get ".well-known/oauth-authorization-server", controller: mapping[:controllers], action: :show
      end

      def authorization_routes(mapping)
        routes.resource(
          :authorization,
          path: "authorize",
          only: %i[create destroy],
          as: mapping[:as],
          controller: mapping[:controllers],
        ) do
          routes.get native_authorization_code_route, action: :show, on: :member if allow_oob_redirect_uris?
          routes.get "/", action: :new, on: :member
        end
      end

      def token_routes(mapping)
        routes.resource(
          :token,
          path: "token",
          only: [:create], as: mapping[:as],
          controller: mapping[:controllers],
        )
      end

      def revoke_routes(mapping)
        routes.post "revoke", controller: mapping[:controllers], action: :revoke
      end

      def pushed_authorization_request_routes(mapping)
        routes.post "par", controller: mapping[:controllers], action: :create
        # RFC 9126 §2.3: other methods are answered with 405. A raw Rack
        # response, so the header name is lowercase as Rack 3 requires.
        routes.match "par", via: :all, to: ->(_env) { [405, { "allow" => "POST" }, []] }
      end

      def introspect_routes(mapping)
        routes.post "introspect", controller: mapping[:controllers], action: :introspect
      end

      def token_info_routes(mapping)
        routes.resource(
          :token_info,
          path: "token/info",
          only: [:show], as: mapping[:as],
          controller: mapping[:controllers],
        )
      end

      def application_routes(mapping)
        routes.resources :doorkeeper_applications,
                         controller: mapping[:controllers],
                         as: :applications,
                         path: "applications"
      end

      def authorized_applications_routes(mapping)
        routes.resources :authorized_applications,
                         only: %i[index destroy],
                         controller: mapping[:controllers]
      end

      def native_authorization_code_route
        Doorkeeper.configuration.native_authorization_code_route
      end

      def allow_oob_redirect_uris?
        Doorkeeper.configuration.allow_oob_redirect_uris
      end

      def pushed_authorization_routes?
        Doorkeeper.configured? && Doorkeeper.config.use_pushed_authorization_requests?
      end

      def introspection_routes?
        Doorkeeper.configured? &&
          !Doorkeeper.config.allow_token_introspection.is_a?(FalseClass)
      end
    end
  end
end
