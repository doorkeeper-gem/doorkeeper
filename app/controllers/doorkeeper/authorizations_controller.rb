# frozen_string_literal: true

module Doorkeeper
  class AuthorizationsController < Doorkeeper::ApplicationController
    include Helpers::PreAuthParams

    # Not for #show: displaying a code already issued is no authorization request.
    before_action :load_pushed_request,
                  only: %i[new create destroy],
                  prepend: true,
                  if: -> { Doorkeeper.config.use_pushed_authorization_requests? }
    before_action :validate_client,
                  only: :new,
                  if: -> { Doorkeeper.config.validate_client_before_resource_owner_authentication? }
    before_action :authenticate_resource_owner!

    def new
      if pre_auth.authorizable?
        render_success
      else
        render_error
      end
    end

    def create
      redirect_or_render(authorize_response)
    end

    # The deny path answers a request the client sent, so it is subject to the
    # same client and redirect URI validation as #create: without it an
    # unregistered redirect_uri was honoured and the user-agent redirected to
    # it, carrying the OAuth `state` (and, since RFC 9207 support was added,
    # the issuer) to an origin of the caller's choosing.
    def destroy
      return if refuse_invalid_client?(pre_auth)

      # Single use (RFC 9126 §4): a request_uri another request used up is not denied twice.
      return render_pushed_request_error(invalid_request_uri_response) if @pushed_request && !@pushed_request.consume!

      redirect_or_render(authorization.deny)
    rescue Doorkeeper::Errors::InvalidTokenStrategy => e
      error_response = get_error_response_from_exception(e)

      if Doorkeeper.configuration.api_only
        render json: error_response.body, status: :bad_request
      else
        render :error, locals: { error_response: error_response }
      end
    end

    private

    # RFC 9126 §4: a request_uri stands for the pushed request, whose
    # parameters replace whatever else the request carries. It is bound to the
    # client it was issued to, and not used up before the request is answered
    # (see #authorize_response), as the resource owner may have to sign in first.
    #
    # Server policy, or the client's, may make PAR the only way in; other
    # requests are refused with invalid_request (RFC 9126 §4). They are not
    # redirected: nothing about them, the redirect URI included, was checked.
    def load_pushed_request
      if params.key?(:request_uri)
        pushed_requests = Doorkeeper.config.pushed_authorization_request_model
        return render_pushed_request_error(server_error_response) unless pushed_requests.storage_ready?

        @pushed_request = pushed_requests.find_valid(params[:request_uri], params[:client_id])
        render_pushed_request_error(invalid_request_uri_response) unless @pushed_request
      elsif pushed_request_required?
        render_pushed_request_error(OAuth::InvalidRequestResponse.new(reason: :pushed_request_required))
      end
    end

    # The client's own requirement (RFC 9126 section 6) is asked of the
    # application model, so a custom one can answer it; one that does not know
    # about it requires nothing. A URL client is discovered here because its
    # metadata can itself require PAR, including on its first authorization.
    def pushed_request_required?
      return true if Doorkeeper.config.require_pushed_authorization_requests?

      client_id = params[:client_id]
      application = if OAuth::ClientIdMetadataDocument.url?(client_id)
                      OAuth::ClientIdMetadataDocument.application(client_id)
                    else
                      Doorkeeper.config.application_model.by_uid(client_id)
                    end
      !!application.try(:require_pushed_authorization_requests?)
    end

    def server_error_response
      OAuth::ErrorResponse.new(name: :server_error, exception_class: Errors::ServerError)
    end

    def invalid_request_uri_response
      OAuth::ErrorResponse.new(name: :invalid_request_uri, exception_class: Errors::InvalidRequestUri)
    end

    def render_pushed_request_error(error_response)
      error_response.raise_exception! if Doorkeeper.config.raise_on_errors?

      render_error_response(error_response)
    end

    def pre_auth_params
      return super unless @pushed_request

      ActionController::Parameters
        .new(@pushed_request.authorization_params)
        .permit(*pre_auth_param_fields, :resource, resource: [])
    end

    def render_success
      if skip_authorization? || can_authorize_response?
        redirect_or_render(authorize_response)
      elsif Doorkeeper.configuration.api_only
        render json: pre_auth
      else
        render :new
      end
    end

    def render_error
      pre_auth.error_response.raise_exception! if Doorkeeper.config.raise_on_errors?

      if Doorkeeper.configuration.redirect_on_errors? && pre_auth.error_response.redirectable?
        redirect_or_render(pre_auth.error_response)
      else
        render_error_response(pre_auth.error_response)
      end
    end

    def render_error_response(error_response)
      if Doorkeeper.configuration.api_only
        render json: error_response.body, status: error_response.status
      else
        render :error, locals: { error_response: error_response }, status: error_response.status
      end
    end

    # Refuses the request before resource owner authentication when the
    # client_id or redirect_uri is missing or invalid.
    #
    # Host applications that need to refuse a client on their own terms (an
    # allow-list, a registry lookup) can override this and call +super+ first:
    #
    #   class AuthorizationsController < Doorkeeper::AuthorizationsController
    #     private
    #
    #     def validate_client
    #       super
    #       return if performed?
    #       return if MyRegistry.allowed?(client_pre_auth.client.application)
    #
    #       head :forbidden
    #     end
    #   end
    def validate_client
      refuse_invalid_client?(client_pre_auth)
    end

    # Renders the error of +pre_authorization+ when its client_id or
    # redirect_uri is missing or invalid, and answers whether the request was
    # refused. Errors are rendered, never redirected, regardless of
    # `handle_auth_errors :redirect`: no failure this check can produce leaves
    # a redirect target worth trusting. Either the client failed first, so the
    # redirect URI was never reached, or the redirect URI is itself the invalid
    # one — and RFC 6749 Section 3.1.2.4 forbids redirecting the user-agent to
    # an invalid redirection URI.
    def refuse_invalid_client?(pre_authorization)
      return false if pre_authorization.client_valid?

      error_response = pre_authorization.error_response
      error_response.raise_exception! if Doorkeeper.config.raise_on_errors?

      render_error_response(error_response)
      true
    end

    # The pre-authentication view of the request. It carries no resource owner
    # (nobody is authenticated yet), so it is kept apart from #pre_auth:
    # owner-dependent validations (authorize_resource_owner_for_client) and the
    # views need the one built with current_resource_owner.
    def client_pre_auth
      @client_pre_auth ||= build_pre_authorization
    end

    def build_pre_authorization(resource_owner = nil)
      pre_authorization = OAuth::PreAuthorization.new(
        Doorkeeper.configuration,
        pre_auth_params,
        resource_owner,
      )
      pre_authorization.preload_client(preloaded_pushed_client) if @pushed_request
      pre_authorization
    end

    # A pushed request was resolved on the primary; carry that client through
    # both pre-authorization passes so replica lag cannot invalidate it again.
    def preloaded_pushed_client
      @preloaded_pushed_client ||= Doorkeeper.config.application_model.with_primary_role do
        OAuth::Client.find(params[:client_id])
      end
    end

    # Never for a client known only from its metadata document, confidential or not: anyone can publish one.
    def can_authorize_response?
      application = pre_auth.client.application
      Doorkeeper.config.custom_access_token_attributes.empty? && application.confidential? &&
        !OAuth::ClientIdMetadataDocument.materialized?(application) && matching_token?
    end

    # Active access token issued for the same client and resource owner with
    # the same set of the scopes exists?
    def matching_token?
      # We don't match tokens on the custom attributes here - we're in the pre-auth here,
      # so they haven't been supplied yet (there are no custom attributes to match on yet)
      @matching_token ||= Doorkeeper.config.access_token_model.matching_token_for(
        pre_auth.client,
        current_resource_owner,
        pre_auth.scopes,
      ) do |token|
        # RFC 8707: a token for a different audience must not satisfy the match.
        Doorkeeper.config.access_token_model.resource_indicators_match?(
          token, pre_auth.resource_indicators&.join(" ").presence,
        )
      end
    end

    def redirect_or_render(auth)
      if auth.redirectable?
        if Doorkeeper.configuration.api_only
          if pre_auth.form_post_response?
            render(
              json: { status: :post, redirect_uri: pre_auth.redirect_uri, body: auth.body },
              status: auth.status,
            )
          else
            render(
              json: { status: :redirect, redirect_uri: auth.redirect_uri },
              status: auth.status,
            )
          end
        elsif pre_auth.form_post_response?
          render :form_post, locals: { auth: auth }
        else
          redirect_to auth.redirect_uri, allow_other_host: true
        end
      else
        render json: auth.body, status: auth.status
      end
    end

    def pre_auth
      @pre_auth ||= build_pre_authorization(current_resource_owner)
    end

    def authorization
      @authorization ||= strategy.request
    end

    def strategy
      @strategy ||= server.authorization_request(pre_auth.response_type)
    end

    def authorize_response
      @authorize_response ||= begin
        unless pre_auth.authorizable?
          response = pre_auth.error_response
          response.raise_exception! if Doorkeeper.config.raise_on_errors?
          return response
        end

        # Single use (RFC 9126 §4): of concurrent requests only one is answered.
        if @pushed_request && !@pushed_request.consume!
          invalid_request_uri_response.raise_exception! if Doorkeeper.config.raise_on_errors?
          return invalid_request_uri_response
        end

        context = build_context(pre_auth: pre_auth)
        before_successful_authorization(context)

        auth = strategy.authorize

        context = build_context(auth: auth)
        after_successful_authorization(context)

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
  end
end
