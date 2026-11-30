# frozen_string_literal: true

module Doorkeeper
  # Pushed Authorization Request endpoint - https://www.rfc-editor.org/rfc/rfc9126
  class PushedAuthorizationRequestsController < Doorkeeper::ApplicationMetalController
    include Helpers::PreAuthParams

    # RFC 9126 §2.3: the error codes of RFC 6749 §5.2 and §4.1.2.1, plus those
    # of extensions involved in validating the request (RFC 8707). Anything
    # else Doorkeeper answers at the authorization endpoint (e.g.
    # invalid_redirect_uri, invalid_code_challenge_method) is sent as the
    # default invalid_request.
    ERROR_CODES = %i[
      invalid_request invalid_client unauthorized_client access_denied
      unsupported_response_type invalid_scope server_error
      temporarily_unavailable invalid_target
    ].freeze

    rescue_from Errors::DoorkeeperError do |e|
      render_error(get_error_response_from_exception(e))
    end

    # RFC 9126 §2.1 lists the steps: authenticate the client as at the token
    # endpoint, refuse a request_uri, then validate the request as the
    # authorization endpoint would.
    def create
      return render_error(server_error) unless pushed_authorization_request_model.storage_ready?

      discover_client_id_metadata_document
      client = server.client
      return render_error(invalid_client) unless client

      return render_error(invalid_request) if request_parameters.key?(:request_uri)

      # client_id is required here as at the authorization endpoint (§2.1),
      # whatever the authentication method. A client_id naming another client
      # than the one authenticated is refused by the methods themselves.
      return render_error(OAuth::InvalidRequestResponse.new(missing_param: :client_id)) if request_parameters[:client_id].blank?

      pre_auth = OAuth::PushedPreAuthorization.new(Doorkeeper.config, authorization_params(client))
      return render_error(pre_auth.error_response) unless pre_auth.valid?

      render_pushed(client)
    end

    private

    # A client known from its metadata document (use_client_id_metadata_documents)
    # may push before it ever reached the authorization endpoint, which is
    # where its document is otherwise first fetched. Fetching it here writes
    # the application row the client is then authenticated against, with the
    # authentication method its document declares, as at the token endpoint.
    def discover_client_id_metadata_document
      client_id = request_parameters[:client_id]
      OAuth::ClientIdMetadataDocument.application(client_id) if OAuth::ClientIdMetadataDocument.url?(client_id)
    end

    # RFC 9126 §2.2
    def render_pushed(client)
      expires_in = Doorkeeper.config.pushed_authorization_request_expires_in
      pushed = pushed_authorization_request_model.push!(client.application, authorization_params(client).to_h, expires_in)

      headers["Cache-Control"] = "no-store"
      render json: { request_uri: pushed.request_uri, expires_in: expires_in }, status: :created
    end

    def pushed_authorization_request_model
      Doorkeeper.config.pushed_authorization_request_model
    end

    # RFC 9126 §2: the parameters are sent in the message body. The client
    # authentication parameters are not part of the authorization request and
    # are not kept; client_id is the authenticated client's.
    def authorization_params(client)
      @authorization_params ||= pre_auth_params(request_parameters).merge(client_id: client.uid)
    end

    def request_parameters
      @request_parameters ||= ActionController::Parameters.new(request.request_parameters)
    end

    def invalid_client
      OAuth::ErrorResponse.new(name: :invalid_client, exception_class: Errors::InvalidClient)
    end

    def invalid_request
      OAuth::InvalidRequestResponse.new(reason: :request_uri_not_allowed)
    end

    def server_error
      OAuth::ErrorResponse.new(name: :server_error, exception_class: Errors::ServerError)
    end

    # RFC 9126 §2.3: the format of token endpoint errors (RFC 6749 §5.2), so
    # no state and no iss, which only authorization responses carry.
    def render_error(error)
      error.raise_exception! if Doorkeeper.config.raise_on_errors?

      name = ERROR_CODES.include?(error.name.to_sym) ? error.name.to_sym : :invalid_request
      headers.merge!(error_headers(name))
      render json: { error: name, error_description: error.description }.compact,
             status: name == :invalid_client ? :unauthorized : :bad_request
    end

    # RFC 6749 §5.2: a 401 to a client that tried the Authorization header
    # carries a challenge for the scheme it used.
    def error_headers(name)
      headers = { "Cache-Control" => "no-store" }
      return headers unless name == :invalid_client && request.authorization.present?

      headers.merge("WWW-Authenticate" => %(Basic realm="#{Doorkeeper.config.realm}"))
    end
  end
end
