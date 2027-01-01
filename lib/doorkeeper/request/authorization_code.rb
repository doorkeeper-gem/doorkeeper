# frozen_string_literal: true

module Doorkeeper
  module Request
    # Resolves the grant and client for an authorization code exchange (RFC 6749 §4.1.3).
    class AuthorizationCode < Strategy
      delegate :client, :parameters, to: :server

      def request
        @request ||= OAuth::AuthorizationCodeRequest.new(
          Doorkeeper.config,
          grant,
          client,
          parameters,
        )
      end

      private

      def grant
        raise Errors::MissingRequiredParameter, :code if parameters[:code].blank?

        grant = Doorkeeper.config.access_grant_model.by_token(parameters[:code])
        raise Errors::MissingRequiredParameter, :client_id if missing_public_client_id?(grant)

        grant
      end

      # RFC 6749 §4.1.3 requires client_id when the client isn't authenticating.
      # A failed authentication attempt must still be handled as invalid_client.
      def missing_public_client_id?(grant)
        request = server.context.request
        return false unless OAuth::ClientAuthentication::None.missing_client_id?(request)

        configured_methods = Doorkeeper.config.client_authentication_methods
        return false unless configured_methods.any? { |method| method.name == :none }
        return false unless grant&.application&.confidential? == false

        # Disabled methods still identify authentication attempts. Configured
        # methods also include legacy extractors outside the registry.
        methods = ClientAuthentication.registered_methods.values | configured_methods
        methods.none? { |method| method.matches_request?(request) }
      end
    end
  end
end
