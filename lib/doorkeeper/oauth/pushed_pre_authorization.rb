# frozen_string_literal: true

module Doorkeeper
  module OAuth
    # Validates an authorization request pushed to the PAR endpoint (RFC 9126
    # §2.1) the way the authorization endpoint would, except that no resource
    # owner is known yet to be authorized for the client.
    class PushedPreAuthorization < PreAuthorization
      # The parent's list, not a copy, so validations an extension adds to
      # PreAuthorization later apply to pushed requests as well.
      def self.validations
        PreAuthorization.validations
      end

      private

      def validate_resource_owner_authorize_for_client
        true
      end
    end
  end
end
