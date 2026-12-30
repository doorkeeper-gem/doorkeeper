# frozen_string_literal: true

module Doorkeeper
  module OAuth
    class ErrorResponse < BaseResponse
      include OAuth::Helpers

      NON_REDIRECTABLE_STATES = %i[invalid_redirect_uri invalid_client].freeze

      def self.from_request(request, attributes = {})
        new(
          attributes.merge(
            name: error_name_for(request.error),
            exception_class: exception_class_for(request.error),
            translate_options: request.error.try(:translate_options),
            state: request.try(:state),
            redirect_uri: request.try(:redirect_uri),
          ),
        )
      end

      def self.error_name_for(error)
        error.respond_to?(:name_for_response) ? error.name_for_response : error
      end

      def self.exception_class_for(error)
        return error if error.respond_to?(:name_for_response)

        "Doorkeeper::Errors::#{error.to_s.classify}".safe_constantize
      end

      private_class_method :error_name_for, :exception_class_for

      delegate :name, :description, :state, to: :@error

      def initialize(attributes = {})
        @access_token_method = attributes[:access_token_method]
        @dpop = attributes[:dpop]
        @error = OAuth::Error.new(*attributes.values_at(:name, :state, :translate_options))
        @exception_class = attributes[:exception_class]
        @redirect_uri = attributes[:redirect_uri]
        @response_on_fragment = attributes[:response_on_fragment]
        @issuer = attributes[:issuer]
      end

      def body
        {
          error: name,
          error_description: description,
          state: state,
          # RFC 9207 scopes the issuer to authorization error responses sent to
          # the client, i.e. the ones redirected back to its redirect_uri. It is
          # supplied only by the authorization endpoint (never token,
          # introspection or protected resource), and gated on redirectable? so
          # non-redirectable errors (invalid_client, invalid_redirect_uri) and
          # out-of-band flows - which render to the user instead of redirecting
          # to the client - do not carry it. Blank values are dropped below.
          iss: (@issuer if redirectable?),
        }.reject do |key, value|
          key == :state && value.is_a?(String) ? value.empty? : value.blank?
        end
      end

      def status
        if name == :invalid_client
          :unauthorized
        else
          :bad_request
        end
      end

      def redirectable?
        !NON_REDIRECTABLE_STATES.include?(name) && !URIChecker.oob_uri?(@redirect_uri)
      end

      def redirect_uri
        if @response_on_fragment
          Authorization::URIBuilder.uri_with_fragment(@redirect_uri, body)
        else
          Authorization::URIBuilder.uri_with_query(@redirect_uri, body)
        end
      end

      def headers
        {
          "Cache-Control" => "no-store, no-cache",
          "Content-Type" => "application/json; charset=utf-8",
          "WWW-Authenticate" => authenticate_info,
        }
      end

      def raise_exception!
        raise exception_class.new(self), description
      end

      protected

      def realm
        Doorkeeper.config.realm
      end

      def exception_class
        return @exception_class if @exception_class

        raise NotImplementedError, "error response must define #exception_class"
      end

      private

      attr_reader :access_token_method, :dpop

      def authenticate_info
        error_name = sanitize_error_values(name)
        error_description = sanitize_error_values(description)

        if dpop_required?
          %(DPoP realm="#{realm}", error="#{error_name}", error_description="#{error_description}", algs="#{dpop_algs}")
        elsif !dpop_supported?
          %(Bearer realm="#{realm}", error="#{error_name}", error_description="#{error_description}")
        elsif dpop_used_to_authenticate?
          %(Bearer, DPoP realm="#{realm}", error="#{error_name}", error_description="#{error_description}", algs="#{dpop_algs}")
        elsif access_token_method
          %(Bearer realm="#{realm}", error="#{error_name}", error_description="#{error_description}", DPoP algs="#{dpop_algs}")
        else
          %(Bearer realm="#{realm}", error="#{error_name}", error_description="#{error_description}", ) +
            %(DPoP realm="#{realm}", error="#{error_name}", error_description="#{error_description}", algs="#{dpop_algs}")
        end
      end

      # This method removes any characters that are invalid in error
      # details per RFC6750.
      #
      # > Values for the "error" and "error_description" attributes
      # > (specified in Appendixes A.7 and A.8 of [RFC6749]) MUST NOT
      # > include characters outside the set %x20-21 (" " or "!") / %x23-5B /
      # > %x5D-7E (ascii "#" to "~" without "\").
      def sanitize_error_values(string)
        string.to_s.each_char.map do |char|
          if char.in?("\x20".encode("utf-8").."\x21".encode("utf-8")) ||
             char.in?("\x23".encode("utf-8").."\x5B".encode("utf-8")) ||
             char.in?("\x5D".encode("utf-8").."\x7E".encode("utf-8"))
            char
          else
            "_"
          end
        end.join("")
      end

      def dpop_algs
        Doorkeeper.config.dpop_signature_algorithms.join(" ")
      end

      def dpop_required?
        dpop == :required
      end

      def dpop_supported?
        Doorkeeper.config.access_token_model.dpop_supported?
      end

      def dpop_used_to_authenticate?
        access_token_method == :from_dpop_authorization
      end
    end
  end
end
