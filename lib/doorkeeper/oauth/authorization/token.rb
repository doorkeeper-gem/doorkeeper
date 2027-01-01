# frozen_string_literal: true

module Doorkeeper
  module OAuth
    module Authorization
      class Token
        attr_reader :pre_auth, :resource_owner, :token

        class << self
          def build_context(pre_auth_or_oauth_client, grant_type, scopes, resource_owner)
            oauth_client = if Doorkeeper.configured? && pre_auth_or_oauth_client.is_a?(Doorkeeper.config.application_model)
                             pre_auth_or_oauth_client
                           elsif pre_auth_or_oauth_client.respond_to?(:application)
                             pre_auth_or_oauth_client.application
                           elsif pre_auth_or_oauth_client.respond_to?(:client)
                             pre_auth_or_oauth_client.client
                           else
                             pre_auth_or_oauth_client
                           end

            Doorkeeper::OAuth::Authorization::Context.new(
              client: oauth_client,
              grant_type: grant_type,
              scopes: scopes,
              resource_owner: resource_owner,
            )
          end

          # TTL for a new access token issued in +context+.
          #
          # When +custom_access_token_expires_in+ is configured and returns a
          # value, that value is used (+Float::INFINITY+ meaning "never
          # expires"). Otherwise the block, when given, supplies the TTL, and
          # without a block it is +access_token_expires_in+.
          #
          # Whatever the source, the result is then capped for a public client
          # by +public_client_access_token_expires_in+ (see
          # +cap_for_public_client+).
          #
          # @yieldreturn [Integer, nil] the TTL to fall back to when no custom
          #   expiration applies (the refresh_token grant passes the TTL of the
          #   token being refreshed here).
          def access_token_expires_in(configuration, context, &fallback)
            fallback ||= -> { configuration.access_token_expires_in }

            expires_in = if configuration.option_defined?(:custom_access_token_expires_in)
                           expiration = configuration.custom_access_token_expires_in.call(context)
                           expiration == Float::INFINITY ? nil : (expiration || fallback.call)
                         else
                           fallback.call
                         end

            cap_for_public_client(configuration, context.client, expires_in)
          end

          # OAuth 2.1 (draft-ietf-oauth-v2-1-15) Section 2.4: the authorization
          # server must limit the exposure of tokens issued to unauthenticated
          # clients. When +public_client_access_token_expires_in+ is configured,
          # +expires_in+ is capped to it unless +application+ is a confidential
          # client. A request that carries no application (client
          # authentication skipped) is treated as a public client, and so is a
          # never-expiring TTL (nil), which becomes the cap.
          #
          # @param application [Doorkeeper::Application, nil]
          # @param expires_in [Integer, String, nil] the TTL the configuration
          #   would issue; a numeric String is compared as a number and
          #   returned as given, for the ORM to cast
          # @return [Integer, String, nil]
          def cap_for_public_client(configuration, application, expires_in)
            cap = public_client_expires_in_cap(configuration, application)
            return expires_in if cap.nil?

            [expires_in, cap].compact.min_by { |ttl| comparable_ttl(ttl) }
          end

          # Whether +access_token+, found for reuse (+reuse_access_token+), can
          # be handed out again to +application+ without exceeding
          # +public_client_access_token_expires_in+. A token issued before the
          # cap was configured, or while the application was still
          # confidential, can outlive it. What counts is the lifetime the token
          # has left, since that is what handing it out again exposes; a
          # never-expiring token never fits under a cap. An ORM extension with
          # its own +find_or_create_for+ should apply the same check to its
          # reuse candidates.
          #
          # @param application [Doorkeeper::Application, nil]
          # @param access_token [Doorkeeper::AccessToken] the candidate for reuse
          # @return [Boolean]
          def within_public_client_expires_in?(configuration, application, access_token)
            cap = public_client_expires_in_cap(configuration, application)
            return true if cap.nil?
            return false if access_token.expires_in.nil?

            access_token.expires_in_seconds <= comparable_ttl(cap)
          end

          def refresh_token_enabled?(server, context)
            if server.refresh_token_enabled?.respond_to?(:call)
              server.refresh_token_enabled?.call(context)
            else
              !!server.refresh_token_enabled?
            end
          end

          private

          # The cap +public_client_access_token_expires_in+ puts on tokens
          # issued to +application+, or nil when none applies. A client known
          # from its metadata document stays capped when it authenticates with
          # private_key_jwt, as anyone can publish one with keys of their own.
          def public_client_expires_in_cap(configuration, application)
            cap = configuration.public_client_access_token_expires_in
            return if cap.nil?
            return if application.respond_to?(:confidential?) && application.confidential? &&
                      !OAuth::ClientIdMetadataDocument.materialized?(application)

            cap
          end

          # A TTL can arrive as a numeric String: read from ENV without #to_i,
          # or returned by a +custom_access_token_expires_in+ callable. The ORM
          # casts it on write, but compared as is it raises against an Integer,
          # and two Strings compare lexicographically ("86400" < "900"). It is
          # compared the way the ORM casts it (#to_i), so the value compared is
          # the value stored.
          def comparable_ttl(ttl)
            ttl.is_a?(String) ? ttl.to_i : ttl
          end
        end

        def initialize(pre_auth, resource_owner)
          @pre_auth       = pre_auth
          @resource_owner = resource_owner
        end

        def issue_token!
          return @token if defined?(@token)

          context = self.class.build_context(
            pre_auth.client,
            Doorkeeper::OAuth::IMPLICIT,
            pre_auth.scopes,
            resource_owner,
          )

          token_attributes = {
            application: application,
            resource_owner: resource_owner,
            scopes: pre_auth.scopes,
            expires_in: self.class.access_token_expires_in(Doorkeeper.config, context),
            use_refresh_token: false,
          }

          # RFC 8707: carry resource indicators to the access token
          if pre_auth.respond_to?(:resource_indicators) && pre_auth.resource_indicators.present?
            unless Doorkeeper.config.access_token_model.resource_indicators_supported?
              raise Doorkeeper::Errors::MissingResourceColumn, "oauth_access_tokens"
            end

            token_attributes[:resource] = pre_auth.resource_indicators.join(" ")
          end

          @token = Doorkeeper.config.access_token_model.find_or_create_for(**token_attributes)
        end

        def application
          return unless pre_auth.client

          pre_auth.client.is_a?(Doorkeeper.config.application_model) ? pre_auth.client : pre_auth.client.application
        end

        def oob_redirect
          {
            controller: controller,
            action: :show,
            access_token: token.plaintext_token,
          }
        end

        def access_token?
          true
        end

        private

        def controller
          @controller ||= begin
            mapping = Doorkeeper::Rails::Routes.mapping[:token_info] || {}
            mapping[:controllers] || "doorkeeper/token_info"
          end
        end
      end
    end
  end
end
