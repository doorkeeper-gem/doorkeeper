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
      return render_error(request_too_large, status: 413) if pushed_request_too_large?
      return render_error(malformed_request) unless valid_form_request?
      return render_error(server_error) unless pushed_authorization_request_model.storage_ready?

      discover_client_id_metadata_document
      client = server.client
      return render_error(invalid_client) unless client

      return render_error(request_uri_not_allowed) if request_parameters.key?(:request_uri)

      # client_id is required here as at the authorization endpoint (§2.1),
      # whatever the authentication method. A client_id naming another client
      # than the one authenticated is refused by the methods themselves.
      return render_error(OAuth::InvalidRequestResponse.new(missing_param: :client_id)) if request_parameters[:client_id].blank?

      pre_auth = OAuth::PushedPreAuthorization.new(Doorkeeper.config, validation_params(client))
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

    # Strong parameters drop a structured scope (scope[a]=b, scope[]=x), which
    # would push the default scopes in its place. It is kept for validation,
    # which refuses it as malformed (RFC 6749 §3.3).
    def validation_params(client)
      return authorization_params(client) unless request_parameters.key?(:scope)

      authorization_params(client).merge(scope: request_parameters[:scope])
    end

    def request_parameters
      @request_parameters ||= ActionController::Parameters.new(request.request_parameters)
    end

    def invalid_client
      OAuth::ErrorResponse.new(name: :invalid_client, exception_class: Errors::InvalidClient)
    end

    # RFC 9126 section 2.3 permits 413 for a request over the server's upper
    # bound. Content-Length is an early rejection; the bounded read enforces
    # the limit when it is absent (for example, for chunked input) and rewinds
    # Rack's input for the normal form parser.
    def pushed_request_too_large?
      maximum_size = Doorkeeper.config.pushed_authorization_request_maximum_size
      declared_size = request.get_header("CONTENT_LENGTH").to_i
      return true if declared_size > maximum_size

      body = request.body
      body.read(maximum_size + 1).to_s.bytesize > maximum_size
    ensure
      body&.rewind
    end

    # RFC 9126 section 2 requires a UTF-8 application/x-www-form-urlencoded
    # body. RFC 6749 treats a repeated scalar OAuth parameter as malformed.
    # Rack collapses repeated form keys, so inspect the raw pairs before using
    # request_parameters. Resource is excluded because RFC 8707 allows it to
    # appear more than once.
    def valid_form_request?
      return false unless request.media_type == "application/x-www-form-urlencoded"

      scalar_parameters = pre_auth_param_fields.map(&:to_s) + %w[
        client_assertion client_assertion_type client_secret request_uri
      ]
      names = URI.decode_www_form(request.raw_post, Encoding::UTF_8).map(&:first)
      bracketed_scalar = names.any? do |name|
        base_name, bracket = name.split("[", 2)
        bracket && scalar_parameters.include?(base_name)
      end
      return false if bracketed_scalar

      names.select { |name| scalar_parameters.include?(name) }.tally.values.none? { |count| count > 1 }
    rescue ArgumentError
      false
    end

    def malformed_request
      OAuth::InvalidRequestResponse.new(reason: :unknown)
    end

    def request_too_large
      OAuth::InvalidRequestResponse.new(reason: :request_too_large)
    end

    def request_uri_not_allowed
      OAuth::InvalidRequestResponse.new(reason: :request_uri_not_allowed)
    end

    def server_error
      OAuth::ErrorResponse.new(name: :server_error, exception_class: Errors::ServerError)
    end

    # RFC 9126 §2.3: the format of token endpoint errors (RFC 6749 §5.2), so
    # no state and no iss, which only authorization responses carry.
    def render_error(error, status: nil)
      error.raise_exception! if Doorkeeper.config.raise_on_errors?

      name = ERROR_CODES.include?(error.name.to_sym) ? error.name.to_sym : :invalid_request
      headers.merge!(error_headers(name))
      status ||= name == :invalid_client ? :unauthorized : :bad_request
      render json: { error: name, error_description: error.description }.compact,
             status: status
    end

    # RFC 6749 §5.2: a 401 to a client that tried the Authorization header
    # carries a challenge for the scheme it used.
    def error_headers(name)
      headers = { "Cache-Control" => "no-store" }
      return headers unless name == :invalid_client && request.authorization.to_s.match?(/\ABasic\s/i)

      headers.merge("WWW-Authenticate" => %(Basic realm="#{Doorkeeper.config.realm}"))
    end
  end
end
