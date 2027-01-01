# frozen_string_literal: true

module Doorkeeper
  module OAuth
    class RefreshTokenRequest < BaseRequest
      include OAuth::Helpers

      validate :token_presence, error: Errors::InvalidRequest
      validate :token,        error: Errors::InvalidGrant
      validate :client,       error: Errors::InvalidClient
      validate :client_match, error: Errors::InvalidGrant
      validate :scope_syntax, error: Errors::InvalidScope
      validate :scope,        error: Errors::InvalidScope
      validate :resource_indicators, error: Errors::InvalidTarget

      attr_reader :access_token, :client, :credentials, :refresh_token
      attr_reader :missing_param

      def initialize(server, refresh_token, credentials, parameters = {})
        @server = server
        @refresh_token = refresh_token
        @credentials = credentials
        @grant_type = Doorkeeper::OAuth::REFRESH_TOKEN
        @original_scopes = parameters[:scope] || parameters[:scopes]
        @refresh_token_parameter = parameters[:refresh_token]
        @raw_resource_indicators = parameters[:resource]
        @client = load_client(credentials) if credentials
      end

      private

      # Resolved through +OAuth::Client+ rather than by looking the row up
      # directly, so this grant applies the same rules the other token
      # endpoint grants do: credentials that carry no secret because their
      # authentication method already proved the client's identity
      # (private_key_jwt) resolve by uid alone. The application record is
      # what is returned, since that is what +#client+ has always exposed
      # here.
      def load_client(credentials)
        Doorkeeper::OAuth::Client.authenticate(credentials)&.application
      end

      def before_successful_response
        if refresh_token_revoked_on_use?
          # No lock, so that several requests exchanging this refresh token
          # during its transition period run side by side (#1779): it is
          # revoked when one of the new tokens is first used. A revocation
          # that lands while the new token is created is caught by reading
          # the presented token again afterwards.
          raise Errors::InvalidGrantReuse if refresh_token_revoked? || transition_period_over?

          # Presenting this refresh token proves the client received it, so
          # the transition period of the one it replaced is over.
          refresh_token.revoke_previous_refresh_token!
          create_access_token
          refuse_if_revoked_meanwhile!
        else
          # Use locking when refresh tokens are revoked immediately
          # to prevent race conditions where multiple tokens could be created
          refresh_token.with_lock do
            raise Errors::InvalidGrantReuse if refresh_token_revoked?

            revoke_refresh_token
            create_access_token
          end
        end
        super
      end

      # Refuses the exchange if the presented refresh token was revoked
      # (RFC 7009, or an application revoking its own) after the check above,
      # and revokes the token just issued for it, with its refresh token, so
      # that nothing outlives the revocation. A revocation after this read
      # comes after the exchange.
      def refuse_if_revoked_meanwhile!
        reload_refresh_token
        return unless refresh_token_revoked?

        access_token.revoke
        raise Errors::InvalidGrantReuse
      end

      # On the primary, like the writes: a lagging read replica may not have
      # the revocation yet. `reload` skips Active Record's query cache.
      def reload_refresh_token
        model = refresh_token.class
        return refresh_token.reload unless model.respond_to?(:with_primary_role)

        model.with_primary_role { refresh_token.reload }
      end

      def refresh_token_revoked_on_use?
        Doorkeeper.config.access_token_model.refresh_token_revoked_on_use?
      end

      # See `AccessTokenMixin.refresh_token_transition_over?`.
      # Only with the option set, so that access token models of ORM
      # extensions without the method keep working when it is not.
      def transition_period_over?
        return false if Doorkeeper.config.refresh_token_transition_period.nil?

        Doorkeeper.config.access_token_model.refresh_token_transition_over?(refresh_token)
      end

      # The presented refresh token can be revoked on its own, leaving the
      # access token it was issued with usable (see
      # `AccessTokenMixin#refresh_token_revoked?`). An access token model
      # that does not implement it (the Sequel and MongoDB adapters ship
      # their own mixins) revokes both together, so the record's own state
      # is the answer.
      def refresh_token_revoked?
        if refresh_token.respond_to?(:refresh_token_revoked?)
          refresh_token.refresh_token_revoked?
        else
          refresh_token.revoked?
        end
      end

      # Revokes the presented refresh token only, or the whole record when
      # the previous access token is not kept on refresh (the default) or
      # the model does not implement `revoke_refresh_token`.
      def revoke_refresh_token
        if refresh_token.respond_to?(:revoke_refresh_token)
          refresh_token.revoke_refresh_token
        else
          refresh_token.revoke
        end
      end

      # RFC 6749 §6: a `scope` parameter that is omitted "is treated as equal
      # to the scope originally granted by the resource owner", and a
      # requested scope must not exceed it. Both are the scope the presented
      # refresh token carries, not the scope of the access token issued with
      # it, which the client may have narrowed on an earlier refresh.
      def default_scopes
        granted_scopes
      end

      # Scope of the presented refresh token. Without the
      # `refresh_token_scopes` column the model reports the access token
      # scope here, which is the behavior Doorkeeper had before the column
      # existed. An access token model that does not implement
      # `refresh_token_scopes` at all (the Sequel and MongoDB adapters ship
      # their own mixins) gets that same behavior.
      def granted_scopes
        @granted_scopes ||= refresh_token.try(:refresh_token_scopes) || refresh_token.scopes
      end

      # True when the access token model implements the granted-scope API
      # and has the column to store it.
      def refresh_token_scopes_supported?
        Doorkeeper.config.access_token_model.try(:refresh_token_scopes_supported?)
      end

      def create_access_token
        attributes = {}.merge(custom_token_attributes_with_data)

        if refresh_token_revoked_on_use?
          attributes[:previous_refresh_token] = refresh_token.refresh_token
        end

        attributes.merge!(resource_indicator_attributes)

        # RFC 6749 §6: "If a new refresh token is issued, the refresh token
        # scope MUST be identical to that of the refresh token included by
        # the client in the request." Carried explicitly so that a narrowed
        # access token does not narrow the refresh token issued with it.
        attributes[:refresh_token_scopes] = granted_scopes.to_s if refresh_token_scopes_supported?

        @access_token = Doorkeeper.config.access_token_model.create_for(
          application: refresh_token.application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: access_token_expires_in,
          use_refresh_token: true,
          **attributes,
        )
      end

      # RFC 8707: carry resource indicators to the new access token.
      # If the refresh request specified a (subset of) resource(s), use those;
      # otherwise inherit the audience of the access token being refreshed.
      #
      # RFC 8707 §2.2: the new refresh token stays bound to every resource
      # the presented one was, whatever audience the access token issued with
      # it is restricted to. Carried explicitly so that a narrowed access
      # token does not narrow the refresh token issued with it.
      def resource_indicator_attributes
        attributes = {}

        if @resolved_resource_indicators.present?
          unless Doorkeeper.config.access_token_model.resource_indicators_supported?
            raise Errors::MissingResourceColumn, "oauth_access_tokens"
          end

          attributes[:resource] = @resolved_resource_indicators.join(" ")
        elsif refresh_token.try(:resource).present?
          attributes[:resource] = refresh_token.resource
        end

        if refresh_token_resource_supported? && granted_resource_indicators.present?
          attributes[:refresh_token_resource] = granted_resource_indicators.join(" ")
        end

        attributes
      end

      # Resources the presented refresh token is bound to. Without the
      # `refresh_token_resource` column the model reports the access token
      # audience here, which is the behavior Doorkeeper had before the column
      # existed. An access token model that does not implement
      # `refresh_token_resource` at all (the Sequel and MongoDB adapters ship
      # their own mixins) gets that same behavior.
      def granted_resource_indicators
        @granted_resource_indicators ||=
          (refresh_token.try(:refresh_token_resource) || refresh_token.try(:resource)).to_s.split
      end

      # True when the access token model implements the granted-resource API
      # and has the column to store it.
      def refresh_token_resource_supported?
        Doorkeeper.config.access_token_model.try(:refresh_token_resource_supported?)
      end

      def resource_owner
        if Doorkeeper.config.polymorphic_resource_owner?
          refresh_token.resource_owner
        else
          refresh_token.resource_owner_id
        end
      end

      # RFC6749
      # 1.5.  Refresh Token
      #
      # Refresh tokens are issued to the client by the authorization server and are
      # used to obtain a new access token when the current access token
      # becomes invalid or expires, or to obtain additional access tokens
      # with identical or narrower scope (access tokens may have a shorter
      # lifetime and fewer permissions than authorized by the resource
      # owner).
      #
      # The TTL of the refreshed token is therefore that of the original token,
      # so that a lifetime given to the grant the token was first issued with
      # survives refreshing (#1364). +custom_access_token_expires_in+ is still
      # consulted, with +Doorkeeper::OAuth::REFRESH_TOKEN+ as the grant type,
      # so a host can decide the TTL of refreshed tokens explicitly; the TTL
      # of the original token is only inherited when the callable returns nil
      # for this grant (or none is configured).
      #
      # The context carries the resource owner record only with a polymorphic
      # resource owner; otherwise the refresh token stores its id alone, and
      # +resource_owner+ is nil as in the client_credentials grant.
      #
      # The context is built directly rather than through
      # +Authorization::Token.build_context+, which unwraps its argument
      # through #application or #client: that suits the OAuth client the other
      # grants pass, but would replace this application record with whatever
      # an application model responding to either method returns (a
      # +belongs_to :client+ association, say).
      def access_token_expires_in
        context = Authorization::Context.new(
          client: refresh_token.application,
          grant_type: grant_type,
          scopes: scopes,
          resource_owner: Doorkeeper.config.polymorphic_resource_owner? ? resource_owner : nil,
        )

        Authorization::Token.access_token_expires_in(server, context) { refresh_token.expires_in }
      end

      def validate_token_presence
        @missing_param = :refresh_token if refresh_token.blank? && @refresh_token_parameter.blank?

        @missing_param.nil?
      end

      def validate_token
        refresh_token.present? && !refresh_token_revoked?
      end

      def validate_client
        return client.present? if credentials.present?

        # RFC 6749 §§6 and 5.2: missing authentication for a confidential
        # client is invalid_client, before the grant ownership check.
        !refresh_token.application&.confidential?
      end

      # @see https://datatracker.ietf.org/doc/html/rfc6749#section-1.5
      #
      def validate_client_match
        return true if refresh_token.application_id.blank?

        client && refresh_token.application_id == client.id
      end

      def validate_scope_syntax
        ScopeChecker.valid_syntax?(@original_scopes)
      end

      def validate_scope
        if @original_scopes.present?
          ScopeChecker.valid?(
            scope_str: @original_scopes,
            server_scopes: granted_scopes,
          )
        else
          true
        end
      end

      # RFC 8707: resource indicators on refresh must be a subset of those
      # bound to the presented refresh token, which keeps every resource of
      # the original grant (Section 2.2) rather than the audience of the
      # access token issued with it.
      #
      # Subset and syntax enforcement run even when no validator is configured
      # as long as the refresh token is already bound to resources: a refresh
      # must never widen the audience beyond what was granted.
      # Only when the feature is disabled AND the refresh token has no stored
      # resources is the `resource` parameter ignored entirely.
      def validate_resource_indicators
        original_resources = granted_resource_indicators

        validator = Doorkeeper.config.resource_indicator_validator

        # Feature effectively off: no validator and nothing already bound to
        # enforce against. Ignore the `resource` parameter.
        return true if validator.nil? && original_resources.blank?

        # The validator receives the OAuth client, as it does at the
        # authorization endpoint and for every other grant, rather than the
        # application record #client holds here.
        @resolved_resource_indicators = ResourceIndicatorValidator.validate!(
          @raw_resource_indicators,
          config_validator: validator,
          client: client && Doorkeeper::OAuth::Client.new(client),
          grant_resource_indicators: original_resources,
          # A token issued before require_resource_indicator was set has no
          # resources to inherit; without this its refreshes would go on
          # issuing tokens with no audience.
          required: Doorkeeper.config.require_resource_indicator && original_resources.blank?,
        )
        true
      rescue Errors::InvalidTarget
        false
      end

      def custom_token_attributes_with_data
        refresh_token
          .attributes
          .with_indifferent_access
          .slice(*Doorkeeper.config.custom_access_token_attributes)
          .symbolize_keys
      end
    end
  end
end
