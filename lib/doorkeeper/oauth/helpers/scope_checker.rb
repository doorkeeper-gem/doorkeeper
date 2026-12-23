# frozen_string_literal: true

module Doorkeeper
  module OAuth
    module Helpers
      module ScopeChecker
        # RFC 6749 §3.3: scope = scope-token *( SP scope-token )
        SCOPE_TOKEN = /[\x21\x23-\x5B\x5D-\x7E]+/
        SCOPE_PATTERN = /\A#{SCOPE_TOKEN}(?: #{SCOPE_TOKEN})*\z/

        # Check the decoded parameter before defaulting or splitting it. Only
        # an empty value counts as omitted (RFC 6749 §§3.1 and 3.2).
        def self.valid_syntax?(scope)
          return true if scope.nil? || scope == ""
          raise Errors::InvalidScopeParameter unless scope.is_a?(String)

          SCOPE_PATTERN.match?(scope)
        end

        class Validator
          attr_reader :parsed_scopes, :scope_str

          def initialize(scope_str, server_scopes, app_scopes, grant_type)
            @parsed_scopes = OAuth::Scopes.from_string(scope_str)
            @scope_str = scope_str
            @valid_scopes = valid_scopes(server_scopes, app_scopes)

            @scopes_by_grant_type = Doorkeeper.config.scopes_by_grant_type[grant_type.to_sym] if grant_type
          end

          def valid?
            scope_str.present? &&
              scope_str !~ /[\n\r\t]/ &&
              @valid_scopes.has_scopes?(parsed_scopes) &&
              permitted_to_grant_type?
          end

          private

          def valid_scopes(server_scopes, app_scopes)
            app_scopes.presence || server_scopes
          end

          def permitted_to_grant_type?
            return true unless @scopes_by_grant_type

            OAuth::Scopes.from_array(@scopes_by_grant_type)
              .has_scopes?(parsed_scopes)
          end
        end

        def self.valid?(scope_str:, server_scopes:, app_scopes: nil, grant_type: nil)
          Validator.new(
            scope_str,
            server_scopes,
            app_scopes,
            grant_type,
          ).valid?
        end
      end
    end
  end
end
