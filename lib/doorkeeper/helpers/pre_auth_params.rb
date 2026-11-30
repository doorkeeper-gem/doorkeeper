# frozen_string_literal: true

module Doorkeeper
  module Helpers
    # The authorization request parameters, shared by the authorization
    # endpoint and the pushed authorization request endpoint (RFC 9126).
    module PreAuthParams
      private

      def pre_auth_params(source = params)
        # RFC 8707: `resource` may appear as a single value (?resource=…) or as
        # a Rails-style array (?resource[]=…&resource[]=…). Both scalar and array
        # forms are permitted through strong parameters.
        #
        # NOTE: The RFC wire format uses repeated keys (?resource=…&resource=…),
        # but Rack collapses those into the last value. Clients targeting this
        # endpoint must use the resource[] bracket syntax for multiple values.
        source
          .slice(*pre_auth_param_fields, :resource)
          .permit(*pre_auth_param_fields, :resource, resource: [])
      end

      def pre_auth_param_fields
        @pre_auth_param_fields ||= custom_access_token_attributes + %i[
          client_id
          code_challenge
          code_challenge_method
          response_type
          response_mode
          redirect_uri
          scope
          state
        ]
      end

      def custom_access_token_attributes
        Doorkeeper.config.custom_access_token_attributes.map(&:to_sym)
      end
    end
  end
end
