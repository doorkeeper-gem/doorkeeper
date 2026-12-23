# frozen_string_literal: true

module Doorkeeper
  module OAuth
    module ClientCredentials
      class Validator
        include Validations
        include OAuth::Helpers

        # RFC 6749 §3.3: scope = scope-token *( SP scope-token )
        SCOPE_TOKEN = /[\x21\x23-\x5B\x5D-\x7E]+/
        SCOPE_PATTERN = /\A#{SCOPE_TOKEN}(?: #{SCOPE_TOKEN})*\z/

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
          @client.present?
        end

        def validate_client_supports_grant_flow
          return if @client.blank?

          Doorkeeper.config.allow_grant_flow_for_client?(
            Doorkeeper::OAuth::CLIENT_CREDENTIALS,
            @client.application,
          )
        end

        # Check the decoded parameter before Scopes.from_string collapses whitespace.
        def validate_scope_syntax
          scope = @request.original_scopes
          return true if scope.nil? || scope == ""
          raise Errors::InvalidScopeParameter unless scope.is_a?(String)

          SCOPE_PATTERN.match?(scope)
        end

        def validate_scopes
          application_scopes = if @client.present?
                                 @client.application.scopes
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
      end
    end
  end
end
