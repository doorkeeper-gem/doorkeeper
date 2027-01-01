# frozen_string_literal: true

require "uri"

require "doorkeeper/oauth/client_authentication/private_key_jwt/key_resolver"
require "doorkeeper/oauth/client_authentication/private_key_jwt/replay_guard"

module Doorkeeper
  module OAuth
    module ClientAuthentication
      # "private_key_jwt" client authentication (RFC 7523 / OIDC Core §9):
      # the client authenticates with a JWT assertion signed by its private
      # key; the server verifies it against the client's published public
      # keys (a jwks attribute on the application model, or keys fetched
      # from its jwks_uri). No shared secret is involved.
      #
      # The "jwt" gem is required only when an assertion is actually
      # authenticated, so servers that don't enable this method don't need
      # the dependency. Its constants are always referenced as ::JWT:
      # doorkeeper-jwt defines Doorkeeper::JWT, which would otherwise shadow
      # the gem everywhere inside this class.
      class PrivateKeyJwt
        CLIENT_ASSERTION_TYPE = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"

        # Assertions are verified against the client's published public
        # keys; no shared secret is involved.
        def self.uses_shared_secret?
          false
        end

        # Asymmetric signature algorithms only: HMAC family (and "none") are
        # shared-secret/unauthenticated and must never verify an assertion.
        ALLOWED_ALGORITHMS = %w[RS256 RS384 RS512 PS256 PS384 PS512 ES256 ES384 ES512].freeze

        # Published as token_endpoint_auth_signing_alg_values_supported in the
        # authorization server metadata, which RFC 8414 §2 requires wherever
        # this method is advertised.
        def self.auth_signing_alg_values
          ALLOWED_ALGORITHMS
        end

        # iss/sub identify the client, aud prevents cross-server replay,
        # exp bounds the assertion lifetime and jti makes it single-use
        # (OIDC Core §9 requires all of these for private_key_jwt).
        REQUIRED_CLAIMS = %w[iss sub aud exp jti].freeze

        # Upper bound on how far in the future an assertion may expire. This
        # both rejects sloppily long-lived assertions and bounds the replay
        # guard's memory.
        MAX_LIFETIME = 3600

        # Upper bound on the length of a jti. The replay guard remembers one
        # for every assertion until that assertion expires, so without a bound
        # the client would choose how much memory each of those entries holds.
        MAX_JTI_LENGTH = 255

        def self.matches_request?(request)
          params = request.request_parameters.with_indifferent_access

          request.post? &&
            params[:client_assertion].present? &&
            params[:client_assertion_type] == CLIENT_ASSERTION_TYPE
        end

        def self.authenticate(request)
          require_jwt!

          # A server that identifies itself nowhere has no audience to check
          # an assertion against, and aud is the only claim that ties one to
          # this server rather than to another one. Nothing can authenticate
          # against an empty list, so the assertion is refused here rather
          # than after the client has been looked up and its keys resolved —
          # which, for a client published through a jwks_uri, would mean an
          # outbound request on every cache miss for an authentication that
          # cannot succeed.
          audiences = acceptable_audiences(request)
          return if audiences.empty?

          params = request.request_parameters.with_indifferent_access
          assertion = params[:client_assertion].to_s

          client_id = unverified_client_id(assertion)
          return if client_id.blank?
          # RFC 7521 §4.2: a client_id parameter sent alongside the assertion
          # must agree with the assertion's issuer.
          return if params[:client_id].present? && params[:client_id] != client_id

          client = OAuth::Client.find(client_id)
          return unless client

          application = client.application
          return Doorkeeper::ClientAuthentication::RejectedCredentials.new if determined_none?(application)

          jwk_set = KeyResolver.jwk_set_for(application)
          return unless jwk_set

          claims = verified_claims(assertion, client_id, jwk_set, audiences)
          return unless claims
          return unless replay_guard.first_use?(
            "#{client_id}:#{claims["jti"]}",
            expires_at: claims["exp"].to_i,
          )

          Doorkeeper::ClientAuthentication::VerifiedCredentials.new(client_id)
        end

        # Whether the client must not authenticate at all: one known from its
        # metadata document whose token endpoint authentication method was
        # determined to be none is refused even when its published keys would
        # verify the assertion (draft-ietf-oauth-client-id-metadata-document-03,
        # Client Authentication). The refusal is returned as credentials, not
        # as nil, so that a grant that accepts a request without client
        # authentication (refresh_token) answers invalid_client as well.
        def self.determined_none?(application)
          OAuth::ClientIdMetadataDocument.materialized?(application) && !application.confidential?
        end
        private_class_method :determined_none?

        # The built-in guard is process-local; a multi-process deployment can
        # supply a shared store through the private_key_jwt_replay_guard
        # config option.
        def self.replay_guard
          Doorkeeper.config.private_key_jwt_replay_guard || ReplayGuard.instance
        end
        private_class_method :replay_guard

        # The issuer read without verifying the signature — only used to
        # locate the client (and thereby its keys); every claim is verified
        # against those keys before the assertion authenticates anyone.
        def self.unverified_client_id(assertion)
          claims = unverified_claims(assertion)
          # A JWT payload is any JSON value, not necessarily an object, and
          # nothing is verified at this point — so the decoded claims are
          # type-checked before being indexed into.
          return unless claims.is_a?(Hash) && well_formed?(claims)

          issuer = claims["iss"]

          issuer if issuer.is_a?(String) && issuer == claims["sub"]
        end
        private_class_method :unverified_client_id

        # The assertion's payload, read without verifying anything, or nil
        # when it does not decode.
        def self.unverified_claims(assertion)
          return unless json_object_header?(assertion)

          claims, = ::JWT.decode(assertion, nil, false)
          claims
        rescue ::JWT::DecodeError
          nil
        end
        private_class_method :unverified_claims

        # RFC 7519 §7.2: the JOSE header is a JSON object. The jwt gem indexes
        # into whatever it parsed as — while reading the payload in its
        # current releases, while verifying in the oldest supported ones — so
        # an array, a number, a boolean or null raises TypeError or
        # NoMethodError rather than a JWT::DecodeError, out of an assertion
        # that takes no key or signature to build. The type is asked here
        # instead of rescuing those two around the gem, which would cover for
        # a bug as readily.
        def self.json_object_header?(assertion)
          JSON.parse(Base64.urlsafe_decode64(assertion.split(".").first.to_s)).is_a?(Hash)
        rescue ArgumentError, JSON::ParserError
          false
        end
        private_class_method :json_object_header?

        # Whether the claims have the JSON types an assertion must have, asked
        # before anything is verified because the jwt gem asks none of it
        # while verifying.
        #
        # RFC 7519 §§4.1.4-4.1.6: exp, nbf, and iat are NumericDates. The gem
        # casts exp and nbf with to_i, which reads a numeric string as a number
        # and raises for the rest — NoMethodError for an array, an object or a
        # boolean, FloatDomainError for the Infinity an exponent too large for
        # a Float (1e400) parses as — and neither is a JWT::DecodeError, while
        # verify_iat: false skips the gem's own iat check. nbf and iat are
        # optional, but a null is no way to leave them out: the key is asked
        # for, since a nil cast would read as 0.
        #
        # A string claim's bytes are tagged as UTF-8 without being checked,
        # and the first regex to touch invalid ones raises ArgumentError
        # (String#blank? is one): the issuer is asked before the client is
        # looked up, the jti before the replay guard is.
        def self.well_formed?(claims)
          numeric_date?(claims["exp"]) &&
            (!claims.key?("nbf") || numeric_date?(claims["nbf"])) &&
            (!claims.key?("iat") || numeric_date?(claims["iat"])) &&
            claims.values_at("iss", "jti").none? { |value| value.is_a?(String) && !value.valid_encoding? }
        end
        private_class_method :well_formed?

        def self.numeric_date?(value)
          value.is_a?(Numeric) && value.finite?
        end
        private_class_method :numeric_date?

        def self.verified_claims(assertion, client_id, jwk_set, audiences)
          claims, = ::JWT.decode(
            assertion,
            nil,
            true,
            algorithms: ALLOWED_ALGORITHMS,
            jwks: jwk_set,
            required_claims: REQUIRED_CLAIMS,
            iss: client_id,
            verify_iss: true,
            sub: client_id,
            verify_sub: true,
            aud: audiences,
            verify_aud: true,
            # Pin every decode option the jwt gem reads from
            # JWT.configuration.decode so host-application defaults cannot
            # weaken exp/nbf checks or impose unrelated iat/jti checks on
            # client assertions.
            verify_expiration: true,
            verify_not_before: true,
            leeway: 0,
            verify_iat: false,
            verify_jti: false,
          )

          # A finite number by now: well_formed? pinned the type before this
          # decode, so exp is compared and handed to the replay guard as it is.
          exp = claims["exp"]
          return unless exp <= Time.now.to_i + MAX_LIFETIME
          return unless claims["jti"].is_a?(String) && claims["jti"].present? && claims["jti"].length <= MAX_JTI_LENGTH

          claims
        rescue ::JWT::DecodeError, OpenSSL::OpenSSLError
          # A published key is only parsed far enough to be usable when it is
          # actually needed to verify a signature, so a structurally valid but
          # mathematically nonsensical key (an EC point that is not on the
          # curve, say) surfaces here as a bare OpenSSL error rather than a
          # JWT one. Both mean the same thing: this assertion does not verify.
          nil
        end
        private_class_method :verified_claims

        # RFC 7523bis expects the issuer identifier as the audience; older
        # deployments use the token endpoint URL. Both are accepted.
        #
        # OIDC Core §9 says the audience SHOULD be the token endpoint URL, and
        # clients follow that for every endpoint they authenticate at — so the
        # token endpoint URL is accepted at the revocation and introspection
        # endpoints too, not just at the endpoint being called.
        #
        # Every acceptable value is built from the server's own configured
        # identity, never from the request: aud is what keeps an assertion
        # minted for another authorization server from being replayed here, so
        # deriving it from the client-supplied Host header would let whoever
        # sends the assertion choose the audience it is checked against. A
        # server that identifies itself nowhere therefore accepts no audience
        # at all, and is warned about that at boot.
        def self.acceptable_audiences(request)
          audiences = [Doorkeeper.config.issuer.presence]
          options = configured_url_options

          if options
            audiences << "#{base_url(options)}#{request.path}"
            audiences << token_endpoint_url(options)
          end

          audiences.compact.uniq
        end
        private_class_method :acceptable_audiences

        # An explicitly configured canonical host wins; failing that, the
        # issuer, when it is an absolute URL (Doorkeeper allows any string).
        def self.configured_url_options
          default = ::Rails.application&.routes&.default_url_options || {}
          return url_options_from(default) if default[:host].present?

          issuer = URI.parse(Doorkeeper.config.issuer.to_s)
          return unless issuer.is_a?(URI::HTTP) && issuer.host.present?

          {
            protocol: "#{issuer.scheme}://",
            host: issuer.host,
            port: (issuer.port unless issuer.port == issuer.default_port),
          }
        rescue URI::InvalidURIError
          nil
        end
        private_class_method :configured_url_options

        def self.url_options_from(default)
          { protocol: default[:protocol] || "https://", host: default[:host], port: default[:port] }
        end
        private_class_method :url_options_from

        def self.base_url(options)
          protocol = options[:protocol].to_s
          protocol = "#{protocol}://" unless protocol.end_with?("://")
          host = options[:port].present? ? "#{options[:host]}:#{options[:port]}" : options[:host]

          "#{protocol}#{host}"
        end
        private_class_method :base_url

        # Built the way MetadataResponse advertises the token endpoint, so a
        # host application that renamed the tokens controller still gets the
        # URL its own metadata publishes.
        def self.token_endpoint_url(url_options)
          mapping = Doorkeeper::Rails::Routes.mapping[:tokens]
          return unless mapping

          ::Rails.application.routes.url_for(
            { controller: "/#{mapping[:controllers]}", action: "create" }.merge(url_options),
          )
        rescue StandardError
          # Routes may be skipped or unmounted; fall back to the other audiences.
          nil
        end
        private_class_method :token_endpoint_url

        # Enabling this method without the gem installed is a deployment
        # mistake, not a protocol error the client could correct — so the
        # explanation has to reach the operator rather than the client. A
        # Doorkeeper::Errors::DoorkeeperError would be translated into an OAuth
        # error response whose "error" value is its message (DoorkeeperError#type
        # returns the message), handing the client a sentence where a registered
        # error code belongs; LoadError keeps the diagnosis in the server's logs
        # and surfaces the request as the server error it is.
        def self.require_jwt!
          require "jwt"
        rescue LoadError
          raise LoadError,
                "private_key_jwt client authentication requires the 'jwt' gem (>= 2.7); " \
                "add it to your Gemfile to use this method"
        end
        private_class_method :require_jwt!
      end
    end
  end
end
