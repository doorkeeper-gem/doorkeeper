# frozen_string_literal: true

module Doorkeeper
  module OAuth
    module ClientCredentials
      class Validator
        include Validations
        include OAuth::Helpers

        validate :client, error: Errors::InvalidClient
        validate :client_supports_grant_flow, error: Errors::UnauthorizedClient
        validate :scope_syntax, error: Errors::InvalidScope
        validate :scopes, error: Errors::InvalidScope

        def initialize(server, request)
          @server = server
          @request = request
          @client = request.client

          validate
        end

        private

        def validate_client
          application.present?
        end

        def validate_client_supports_grant_flow
          return if application.blank?

          Doorkeeper.config.allow_grant_flow_for_client?(
            Doorkeeper::OAuth::CLIENT_CREDENTIALS,
            application,
          )
        end

        def validate_scope_syntax
          ScopeChecker.valid_syntax?(@request.original_scopes)
        end

        def validate_scopes
          application_scopes = if application.present?
                                 application.scopes
                               else
                                 ""
                               end
          return true if @request.scopes.blank? && application_scopes.blank?

          ScopeChecker.valid?(
            scope_str: @request.scopes.to_s,
            server_scopes: @server.scopes,
            app_scopes: application_scopes,
            grant_type: Doorkeeper::OAuth::CLIENT_CREDENTIALS,
          )
        end

        def application
          return if @client.blank?

          @client.is_a?(Doorkeeper.config.application_model) ? @client : @client.application
        end
      end
    end
  end
end
