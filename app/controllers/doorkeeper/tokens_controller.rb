# frozen_string_literal: true

module Doorkeeper
  class TokensController < Doorkeeper::ApplicationMetalController
    before_action :validate_presence_of_client, only: [:revoke]

    rescue_from Errors::DoorkeeperError do |e|
      handle_token_exception(e)
    end

    def create
      headers.merge!(authorize_response.headers)
      set_basic_challenge if basic_authentication_failed?

      render json: authorize_response.body,
             status: authorize_response.status
    end

    # OAuth 2.0 Token Revocation - https://datatracker.ietf.org/doc/html/rfc7009
    def revoke
      # The authorization server responds with HTTP status code 200 if the client
      # submitted an invalid token or the token has been revoked successfully.
      if token.blank?
        render json: {}, status: 200
      # The authorization server validates [...] and whether the token
      # was issued to the client making the revocation request. If this
      # validation fails, the request is refused and the client is informed
      # of the error by the authorization server as described below.
      elsif authorized?
        revoke_token
        render json: {}, status: 200
      else
        render json: revocation_error_response, status: :bad_request
      end
    end

    # OAuth 2.0 Token Introspection - https://datatracker.ietf.org/doc/html/rfc7662
    def introspect
      introspection = OAuth::TokenIntrospection.new(server, token, token_type: presented_token_type)

      if introspection.authorized?
        render json: introspection.to_json, status: 200
      else
        error = introspection.error_response
        headers.merge!(error.headers)
        set_basic_challenge if basic_authentication_failed?(error)

        render json: error.body, status: error.status
      end
    end

    private

    # RFC 6749 §§3.2 and 11.2.2: state belongs to the authorization endpoint.
    def error_response_state
      nil
    end

    def validate_presence_of_client
      return if Doorkeeper.config.skip_client_authentication_for_password_grant && !token&.application_id?
      return if server.client

      render_invalid_client
    end

    def basic_credentials?
      ::ActionController::HttpAuthentication::Basic.has_basic_credentials?(request)
    end

    def basic_authentication_failed?(error_response = authorize_response)
      error_response.is_a?(OAuth::ErrorResponse) &&
        error_response.name == :invalid_client &&
        basic_credentials?
    end

    # RFC 6749 §5.2 requires a matching challenge for failed HTTP Basic
    # authentication, including on revocation (RFC 7009 §2.2.1) and
    # introspection (RFC 7662 §2.3).
    def set_basic_challenge
      realm = Doorkeeper.config.realm.to_s.gsub(/["\\]/) { |char| "\\#{char}" }
      headers["WWW-Authenticate"] = %(Basic realm="#{realm}")
    end

    def render_invalid_client
      error = OAuth::ErrorResponse.new(name: :invalid_client)
      if basic_credentials?
        set_basic_challenge
        render json: error.body, status: :unauthorized
      else
        render json: error.body, status: :bad_request
      end
    end

    # OAuth 2.0 Section 2.1 defines two client types, "public" & "confidential".
    #
    # RFC7009
    # Section 5. Security Considerations
    # A malicious client may attempt to guess valid tokens on this endpoint
    # by making revocation requests against potential token strings.
    # According to this specification, a client's request must contain a
    # valid client_id, in the case of a public client, or valid client
    # credentials, in the case of a confidential client. The token being
    # revoked must also belong to the requesting client.
    #
    # Once a client is authenticated, it must be authorized to
    # revoke the provided access or refresh token. This ensures one client
    # cannot revoke another's tokens.
    #
    # Doorkeeper checks token ownership for any token that has an
    # application_id set. Tokens issued without a client (application_id
    # is null) can be revoked without client authorization.
    #
    # https://datatracker.ietf.org/doc/html/rfc6749#section-2.1
    # https://datatracker.ietf.org/doc/html/rfc7009
    def authorized?
      # Token belongs to specific client, so we need to check if
      # authenticated client could access it.
      if token.application_id?
        # We authorize client by comparing client and token application IDs
        server.client && server.client.id == token.application_id
      else
        # Token was issued without client, authorization unnecessary
        true
      end
    end

    def revoke_token
      # The authorization server responds with HTTP status code 200 if the token
      # has been revoked successfully or if the client submitted an invalid
      # token
      revocable_token.revoke if revocable_token.revocable?
    end

    def token
      revocable_token&.token
    end

    def revocable_token
      return @revocable_token if defined? @revocable_token

      # The hint is a lookup-order optimization, not a filter: a client is
      # explicitly allowed to guess it wrong, so when the lookup by the hinted
      # type finds nothing, RFC 7009 §2.1 and RFC 7662 §2.1 require the search
      # to extend across the other supported token type.
      @revocable_token =
        if params[:token_type_hint] == "refresh_token"
          refresh_token || access_token
        else
          access_token || refresh_token
        end
    end

    def refresh_token
      token = Doorkeeper.config.access_token_model.by_refresh_token(params["token"])
      return unless token

      RevocableTokens::RevocableRefreshToken.new(token)
    end

    # Revocation (RFC 7009) and introspection (RFC 7662) deliberately share
    # the same request shape — `token` plus an optional `token_type_hint` —
    # so both actions resolve the presented token through #revocable_token.
    # The wrapper type doubles as the record of which credential the client
    # actually presented.
    def presented_token_type
      revocable_token.is_a?(RevocableTokens::RevocableRefreshToken) ? :refresh_token : :access_token
    end

    def access_token
      token = Doorkeeper.config.access_token_model.by_token(params["token"])
      return unless token

      RevocableTokens::RevocableAccessToken.new(token)
    end

    def strategy
      @strategy ||= server.token_request(params[:grant_type])
    end

    def authorize_response
      @authorize_response ||= begin
        before_successful_authorization
        auth = strategy.authorize
        context = build_context(auth: auth)
        after_successful_authorization(context) unless auth.is_a?(Doorkeeper::OAuth::ErrorResponse)
        auth
      end
    end

    def build_context(**attributes)
      Doorkeeper::OAuth::Hooks::Context.new(**attributes)
    end

    def before_successful_authorization(context = nil)
      Doorkeeper.config.before_successful_authorization.call(self, context)
    end

    def after_successful_authorization(context)
      Doorkeeper.config.after_successful_authorization.call(self, context)
    end

    def revocation_error_response
      error_description = I18n.t(:unauthorized, scope: %i[doorkeeper errors messages revoke])

      { error: :unauthorized_client, error_description: error_description }
    end
  end
end
