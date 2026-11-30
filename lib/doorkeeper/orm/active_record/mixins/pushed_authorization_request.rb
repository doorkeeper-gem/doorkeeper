# frozen_string_literal: true

module Doorkeeper::Orm::ActiveRecord::Mixins
  # ActiveRecord implementation of the pushed authorization request model
  # (RFC 9126). Include it into a custom model configured through
  # +pushed_authorization_request_class+.
  #
  # Needs the table added by `rails generate doorkeeper:pushed_authorization_requests`.
  module PushedAuthorizationRequest
    extend ActiveSupport::Concern

    included do
      # The table the generator creates. A custom model can set its own.
      self.table_name = "#{table_name_prefix}oauth_pushed_authorization_requests#{table_name_suffix}"

      include ::Doorkeeper::PushedAuthorizationRequestMixin

      validates :application_id, :reference, :authorization_params_json, :expires_at, presence: true
    end

    # The column is named after what it holds in the generated migration.
    def authorization_params_json
      self[:authorization_params]
    end

    # The request is single use (RFC 9126 §4, §7.3) and an expired one MUST
    # be rejected (§4). Both are checked by the one atomic delete: of two
    # concurrent requests only one gets to use it, and a request that expired
    # while being processed is not used at all (it is left to delete_expired).
    #
    # On the primary, as the request may be a GET a replica would serve.
    def consume!
      self.class.with_primary_role do
        self.class.where(id: id).where(self.class.arel_table[:expires_at].gt(Time.current)).delete_all == 1
      end
    end

    # The contract of Doorkeeper::PushedAuthorizationRequestMixin.
    module ClassMethods
      # Whether the table is there. Without it the endpoints answer
      # server_error instead of raising out of the controller.
      def storage_ready?
        return true if table_exists?

        ::Rails.logger.error(
          "[DOORKEEPER] use_pushed_authorization_requests is enabled but the " \
          "#{table_name} table is missing. Run " \
          "`rails generate doorkeeper:pushed_authorization_requests` and apply the migration.",
        )
        false
      end

      # @param application [Doorkeeper::Application] the authenticated client
      # @param authorization_params [Hash] the validated authorization request parameters
      # @param expires_in [Integer] lifetime in seconds
      def push!(application, authorization_params, expires_in)
        with_primary_role do
          create!(
            application_id: application.id,
            reference: generate_reference,
            authorization_params: authorization_params.to_json,
            expires_at: Time.current + expires_in,
          )
        end
      end

      # The unexpired request +request_uri+ refers to, when it was pushed by
      # the client +client_id+ (RFC 9126 §2.2: the request_uri is bound to
      # its client).
      #
      # Read from the primary: the request was pushed by the client's own
      # backchannel POST, so a replica serving the user-agent's GET may not
      # have it yet, nor the application row a metadata-document client's
      # push wrote. The client is looked up as everywhere else, so a client_id
      # a loose collation equates with a metadata-document client's URL is
      # not taken for it (draft-03, Client Identifier URL).
      def find_valid(request_uri, client_id)
        reference = reference_from(request_uri)
        return unless reference && client_id.present?

        with_primary_role do
          client = Doorkeeper::OAuth::Client.find(client_id.to_s)
          next unless client

          where(application_id: client.id, reference: reference)
            .where(arel_table[:expires_at].gt(Time.current))
            .first
        end
      end

      def delete_expired
        where(arel_table[:expires_at].lt(Time.current)).in_batches(&:delete_all)
      end
    end
  end
end
