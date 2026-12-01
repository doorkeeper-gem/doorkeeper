# frozen_string_literal: true

module Doorkeeper
  # ORM-independent part of the pushed authorization request model (RFC 9126).
  #
  # An ORM integration includes it and implements the rest of the contract
  # the endpoints rely on (see Orm::ActiveRecord::Mixins::PushedAuthorizationRequest):
  #
  # * +storage_ready?+ - whether requests can be stored
  # * +push!(application, authorization_params, expires_in)+ - stores a
  #   request, generating its +reference+ with +generate_reference+
  # * +find_valid(request_uri, client_id)+ - the unexpired request
  #   +request_uri+ refers to, pushed by the client +client_id+
  # * +delete_expired+ - removes expired requests
  # * +#consume!+ - deletes the request unless it has expired, answering true
  #   for exactly one caller: single use (RFC 9126 §4, §7.3) and the refusal
  #   of an expired request_uri (§4) depend on it being atomic
  # * +#reference+ and +#authorization_params_json+ readers
  module PushedAuthorizationRequestMixin
    extend ActiveSupport::Concern

    include Models::Concerns::WriteToPrimary

    # RFC 9126 §2.2: the request_uri is an opaque reference. The URN namespace
    # is the one RFC 9126 §2.2 uses in its examples.
    REQUEST_URI_PREFIX = "urn:ietf:params:oauth:request_uri:"

    def request_uri
      "#{REQUEST_URI_PREFIX}#{reference}"
    end

    # @return [Hash] the authorization request parameters that were pushed
    def authorization_params
      JSON.parse(authorization_params_json)
    end

    # Helpers for the ORM implementations.
    module ClassMethods
      # RFC 9126 §2.2 / RFC 6749 §10.10: a CSPRNG value, always URL-safe so it
      # survives in the URN and in a query string unencoded, and independent
      # of the configured token generator.
      def generate_reference
        SecureRandom.urlsafe_base64(32)
      end

      # The reference +request_uri+ carries, or nil when it is not one of this
      # server's request URIs.
      def reference_from(request_uri)
        request_uri = request_uri.to_s
        request_uri.delete_prefix(REQUEST_URI_PREFIX) if request_uri.start_with?(REQUEST_URI_PREFIX)
      end
    end
  end
end
