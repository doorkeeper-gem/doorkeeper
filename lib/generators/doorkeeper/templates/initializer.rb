# frozen_string_literal: true

Doorkeeper.configure do
  # Change the ORM that doorkeeper will use (requires ORM extensions installed).
  # Check the list of supported ORMs here: https://github.com/doorkeeper-gem/doorkeeper#orms
  orm :active_record

  # Enable support for multiple database configurations with read replicas.
  # When enabled, Doorkeeper will wrap database write operations to ensure they
  # use the primary (writable) database when automatic role switching is enabled.
  #
  # For ActiveRecord (Rails 6.1+), this uses `ActiveRecord::Base.connected_to(role: :writing)`.
  # Other ORM extensions can implement their own primary database targeting logic.
  #
  # enable_multiple_database_roles
  #
  # This prevents `ActiveRecord::ReadOnlyError` when using read replicas with Rails
  # automatic role switching. Enable this if your application uses multiple databases
  # with automatic role switching for read replicas.
  #
  # See: https://guides.rubyonrails.org/active_record_multiple_databases.html#activating-automatic-role-switching

  # This block will be called to check whether the resource owner is authenticated or not.
  resource_owner_authenticator do
    raise "Please configure doorkeeper resource_owner_authenticator block located in #{__FILE__}"
    # Put your resource owner authentication logic here.
    # Example implementation:
    #   User.find_by(id: session[:user_id]) || redirect_to(new_user_session_url)
  end

  # If you didn't skip applications controller from Doorkeeper routes in your application routes.rb
  # file then you need to declare this block in order to restrict access to the web interface for
  # adding oauth authorized applications. In other case it will return 403 Forbidden response
  # every time somebody will try to access the admin web interface.
  #
  # admin_authenticator do
  #   # Put your admin authentication logic here.
  #   # Example implementation:
  #
  #   if current_user
  #     head :forbidden unless current_user.admin?
  #   else
  #     redirect_to sign_in_url
  #   end
  # end

  # You can use your own model classes if you need to extend (or even override) default
  # Doorkeeper models such as `Application`, `AccessToken` and `AccessGrant.
  #
  # By default Doorkeeper ActiveRecord ORM uses its own classes:
  #
  # access_token_class "Doorkeeper::AccessToken"
  # access_grant_class "Doorkeeper::AccessGrant"
  # application_class "Doorkeeper::Application"
  #
  # Don't forget to include Doorkeeper ORM mixins into your custom models:
  #
  #   *  ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessToken - for access token
  #   *  ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessGrant - for access grant
  #   *  ::Doorkeeper::Orm::ActiveRecord::Mixins::Application - for application (OAuth2 clients)
  #
  # For example:
  #
  # access_token_class "MyAccessToken"
  #
  # class MyAccessToken < ApplicationRecord
  #   include ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessToken
  #
  #   self.table_name = "hey_i_wanna_my_name"
  #
  #   def destroy_me!
  #     destroy
  #   end
  # end

  # Enables polymorphic Resource Owner association for Access Tokens and Access Grants.
  # By default this option is disabled.
  #
  # Make sure you properly setup you database and have all the required columns (run
  # `bundle exec rails generate doorkeeper:enable_polymorphic_resource_owner` and execute Rails
  # migrations).
  #
  # If this option enabled, Doorkeeper will store not only Resource Owner primary key
  # value, but also it's type (class name). See "Polymorphic Associations" section of
  # Rails guides: https://guides.rubyonrails.org/association_basics.html#polymorphic-associations
  #
  # [NOTE] If you apply this option on already existing project don't forget to manually
  # update `resource_owner_type` column in the database and fix migration template as it will
  # set NOT NULL constraint for Access Grants table.
  #
  # use_polymorphic_resource_owner

  # If you are planning to use Doorkeeper in Rails 5 API-only application, then you might
  # want to use API mode that will skip all the views management and change the way how
  # Doorkeeper responds to a requests.
  #
  # api_only

  # Enforce token request content type to application/x-www-form-urlencoded.
  # It is not enabled by default to not break prior versions of the gem.
  #
  # enforce_content_type

  # Authorization Code expiration time (default: 10 minutes).
  #
  # authorization_code_expires_in 10.minutes

  # Access token expiration time (default: 2 hours).
  # If you set this to `nil` Doorkeeper will not expire the token and omit expires_in in response.
  # It is RECOMMENDED to set expiration time explicitly.
  # Prefer access_token_expires_in 100.years or similar,
  # which would be functionally equivalent and avoid the risk of unexpected behavior by callers.
  #
  # access_token_expires_in 2.hours

  # Assign custom TTL for access tokens. Will be used instead of access_token_expires_in
  # option if defined. In case the block returns `nil` value Doorkeeper fallbacks to
  # +access_token_expires_in+ configuration option value. If you really need to issue a
  # non-expiring access token (which is not recommended) then you need to return
  # Float::INFINITY from this block.
  #
  # The block is also called for the refresh_token grant (`context.grant_type` is
  # Doorkeeper::OAuth::REFRESH_TOKEN). Returning `nil` there keeps the TTL of the token
  # being refreshed rather than falling back to +access_token_expires_in+.
  #
  # `context` has the following properties available:
  #
  #   * `client` - the client application record (Doorkeeper::Application, or nil when client authentication was skipped)
  #   * `grant_type` - the grant type of the request (see Doorkeeper::OAuth)
  #   * `scopes` - the requested scopes (see Doorkeeper::OAuth::Scopes)
  #   * `resource_owner` - authorized resource owner instance (if present)
  #
  # custom_access_token_expires_in do |context|
  #   context.client.additional_settings.implicit_oauth_expiration
  # end

  # Cap the lifetime of access tokens issued to public (non-confidential) clients,
  # for every grant including refresh_token, whatever +access_token_expires_in+ or
  # +custom_access_token_expires_in+ would have given them (a never-expiring token
  # is capped too). OAuth 2.1 (Section 2.4) requires an authorization server to limit
  # the exposure of tokens issued to unauthenticated clients. A request without a
  # client (e.g. with +skip_client_authentication_for_password_grant+) is treated as a
  # public client. Confidential clients are not affected. Disabled (nil) by default.
  #
  # With +reuse_access_token+ enabled, an existing token that would outlive the cap
  # (issued before the cap was configured, or while the client was confidential) is
  # not reused for a public client; a new, capped token is issued instead.
  #
  # public_client_access_token_expires_in 1.hour

  # Use a custom class for generating the access token.
  # See https://doorkeeper.gitbook.io/guides/configuration/other-configurations#custom-access-token-generator
  #
  # access_token_generator '::Doorkeeper::JWT'

  # Use a custom class for generating the refresh token. It is given the same
  # attributes as access_token_generator's class, and its generate method
  # returns the refresh token's value (to add a prefix that secret scanners
  # recognize, say). Defaults to Doorkeeper::OAuth::Helpers::UniqueToken.
  #
  # refresh_token_generator '::MyApp::RefreshTokenGenerator'

  # The controller +Doorkeeper::ApplicationController+ inherits from.
  # Defaults to +ActionController::Base+ unless +api_only+ is set, which changes the default to
  # +ActionController::API+. The return value of this option must be a stringified class name.
  # See https://doorkeeper.gitbook.io/guides/configuration/other-configurations#custom-controllers
  #
  # base_controller 'ApplicationController'

  # Reuse access token for the same resource owner within an application (disabled by default).
  #
  # This option protects your application from creating new tokens before old **valid** one becomes
  # expired so your database doesn't bloat. Keep in mind that when this option is enabled Doorkeeper
  # doesn't update existing token expiration time, it will create a new token instead if no active matching
  # token found for the application, resources owner and/or set of scopes.
  # Rationale: https://github.com/doorkeeper-gem/doorkeeper/issues/383
  #
  # Matching considers only the application, resource owner, scopes, custom access token
  # attributes (see +custom_access_token_attributes+) and whether a refresh token is
  # expected — not the authorization request that produced the token. Separate authorization
  # grants for the same combination share a single access token, so concurrent sessions of
  # the same client become interdependent (e.g. refreshing the token in one session revokes
  # it for the others). If you need independent tokens per session or device, keep this
  # option disabled or differentiate the sessions with +custom_access_token_attributes+.
  # See https://github.com/doorkeeper-gem/doorkeeper/issues/1693
  #
  # You can not enable this option together with +hash_token_secrets+.
  #
  # reuse_access_token

  # In case you enabled `reuse_access_token` option Doorkeeper will try to find matching
  # token using `matching_token_for` Access Token API that searches for valid records
  # in batches in order not to pollute the memory with all the database records. By default
  # Doorkeeper uses batch size of 10 000 records. You can increase or decrease this value
  # depending on your needs and server capabilities.
  #
  # token_lookup_batch_size 10_000

  # Set a limit for token_reuse if using reuse_access_token option
  #
  # This option limits token_reusability to some extent.
  # If not set then access_token will be reused unless it expires.
  # Rationale: https://github.com/doorkeeper-gem/doorkeeper/issues/1189
  #
  # This option should be a percentage(i.e. (0,100])
  #
  # token_reuse_limit 100

  # Only allow one valid access token obtained via client credentials
  # per client. If a new access token is obtained before the old one
  # expired, the old one gets revoked (disabled by default)
  #
  # When enabling this option, make sure that you do not expect multiple processes
  # using the same credentials at the same time (e.g. web servers spanning
  # multiple machines and/or processes).
  #
  # revoke_previous_client_credentials_token

  # Issue client credentials tokens to public (non-confidential) applications as
  # well. Not recommended: RFC 6749 Section 4.4 limits the grant to confidential
  # clients, as a public client is known by its client_id alone and anyone who
  # knows that id would get a token in the name of the application. By default
  # such a request is refused with unauthorized_client.
  #
  # allow_client_credentials_grant_for_public_clients true

  # Only allow one valid access token obtained via authorization code
  # per client. If a new access token is obtained before the old one
  # expired, the old one gets revoked (disabled by default)
  #
  # revoke_previous_authorization_code_token

  # Require all clients (including confidential ones) to use PKCE when using an
  # authorization code to obtain an access_token (disabled by default)
  #
  # Needs the PKCE columns on the access grants table: run
  # `rails generate doorkeeper:pkce` and migrate first. Without them the
  # authorization code flow is refused with a `server_error`.
  #
  # force_pkce

  # Accept the non-standard out-of-band redirect URIs urn:ietf:wg:oauth:2.0:oob
  # and urn:ietf:wg:oauth:2.0:oob:auto, which are not part of OAuth 2.1, and draw
  # the page that shows the code (oauth/authorize/native). By default they are
  # refused when an application is registered and at the authorization endpoint;
  # applications already stored with such a URI get invalid_redirect_uri.
  #
  # allow_oob_redirect_uris true

  # Accept the https URL of a client's metadata document as its client_id
  # (draft-ietf-oauth-client-id-metadata-document). +scopes+ caps what it may request.
  # Public or authenticating with private_key_jwt, these clients are unregistered: they get
  # authorization codes only, always with S256 PKCE, and skip_authorization does not apply
  # to them. Needs the column of
  # `rails generate doorkeeper:client_id_metadata_documents` and the PKCE columns of
  # `rails generate doorkeeper:pkce` (ActiveRecord only). With
  # validate_client_before_resource_owner_authentication, documents are fetched and rows
  # written before anyone signs in. A failed fetch refuses the client, also a known one
  # (draft-03, Metadata Discovery Errors): new authorizations fail until its host answers
  # again, while issued tokens and refresh keep working. Turning the option off refuses those
  # clients, but access tokens already issued stay valid until they expire.
  #
  # use_client_id_metadata_documents scopes: %w[read]

  # Without this, any https URL can become a client. To accept known clients only, compare
  # the host (a prefix check like start_with?("https://claude.ai") also matches claude.ai.evil.com).
  # A client taken off the list is refused at the authorization and token endpoints, also on
  # refresh; access tokens already issued stay valid until they expire.
  #
  # allow_client_id_metadata_document do |client_id|
  #   %w[claude.ai chatgpt.com].include?(URI(client_id).host)
  # end

  # Validate the authorization request's client_id and redirect_uri before
  # authenticating the resource owner, so users are not sent through login for
  # a request that can only fail (RFC 6749 Section 4.1.2.1 asks for the
  # resource owner to be informed of an invalid client_id, Section 3.1.2.4 of
  # an invalid redirect URI). Disabled by default: enabling it changes when
  # your `resource_owner_authenticator` block runs, and lets an unauthenticated
  # party learn whether a client_id is registered (client identifiers are not
  # confidential per RFC 6749 Section 2.2). To refuse clients on your own terms
  # as well, override Doorkeeper::AuthorizationsController#validate_client.
  #
  # validate_client_before_resource_owner_authentication

  # Hash access and refresh tokens before persisting them.
  # This will disable the possibility to use +reuse_access_token+
  # since plain values can no longer be retrieved.
  #
  # Note: If you are already a user of doorkeeper and have existing tokens
  # in your installation, they will be invalid without adding 'fallback: :plain'.
  # Read the note on the fallback option below before you do: it is a setting
  # for the migration period, not a permanent one.
  #
  # hash_token_secrets
  # By default, token secrets will be hashed using the
  # +Doorkeeper::Hashing::SHA256+ strategy.
  #
  # If you wish to use another hashing implementation, you can override
  # this strategy as follows:
  #
  # hash_token_secrets using: '::Doorkeeper::Hashing::MyCustomHashImpl'
  #
  # Keep in mind that changing the hashing function will invalidate all existing
  # secrets, if there are any.

  # Hash application secrets before persisting them.
  #
  # hash_application_secrets
  #
  # By default, applications will be hashed
  # with the +Doorkeeper::SecretStoring::SHA256+ strategy.
  #
  # If you wish to use bcrypt for application secret hashing, uncomment
  # this line instead:
  #
  # hash_application_secrets using: '::Doorkeeper::SecretStoring::BCrypt'

  # When the above option is enabled, and a hashed token or secret is not found,
  # you can allow to fall back to another strategy, so that values written
  # before hashing was enabled remain valid. For users upgrading doorkeeper and
  # wishing to enable hashing, that is the fallback to plain tokens, added with
  # 'fallback: :plain', e.g. :
  #
  # hash_application_secrets using: '::Doorkeeper::SecretStoring::BCrypt', fallback: :plain
  #
  # [IMPORTANT] The fallback is meant for the migration period only, and should
  # be removed once every row has been migrated to the hashed format. A value
  # found through the fallback is rewritten in the new format as it is used, so
  # rows migrate themselves as their tokens and secrets are presented; rows that
  # are never presented again keep their old format until you migrate or clean
  # them up yourself. Doorkeeper warns at boot for as long as a fallback is
  # configured.
  #
  # While 'fallback: :plain' is configured, a stored value is itself a valid
  # credential: the fallback looks the column up by the value exactly as it was
  # given, so whatever the column holds authenticates. What the hashing above is
  # meant to protect you from - a database dump, a read-only SQL injection, a
  # query written to a log - still yields usable tokens and secrets. Protect the
  # contents of those columns as carefully as plaintext credentials for as long
  # as it is configured, and remove it as soon as the migration is done. A
  # fallback to another hashing strategy still transforms what it stores, so
  # only the reminder above applies to it.

  # Issue access tokens with refresh token (disabled by default), you may also
  # pass a block which accepts `context` to customize when to give a refresh
  # token or not. Similar to +custom_access_token_expires_in+, `context` has
  # the following properties:
  #
  # `client` - the client application record (Doorkeeper::Application, or nil when client authentication was skipped)
  # `grant_type` - the grant type of the request (see Doorkeeper::OAuth)
  # `scopes` - the requested scopes (see Doorkeeper::OAuth::Scopes)
  #
  # use_refresh_token

  # Keep the previous access token usable until it expires when its refresh token
  # is exchanged for a new one (the refresh_token grant revokes both by default).
  # Only the exchanged refresh token is revoked, so clients that refresh ahead of
  # expiry, or from several processes at once, do not have requests that are still
  # in flight with the previous access token rejected.
  #
  # NOTE: you must also run the rails g doorkeeper:refresh_token_revoked_at generator
  # to provide the necessary support. Without the `refresh_token_revoked_at` column
  # this option has no effect.
  #
  # revoke_previous_access_token_on_refresh false

  # With refresh tokens revoked on use (`rails generate doorkeeper:previous_refresh_token`),
  # a refresh token stays usable after it is exchanged until the access token it
  # was exchanged for is first used, so a client whose response was lost, or that
  # refreshed twice at once, can repeat the refresh. That transition period has no
  # time limit by default: a client that refreshes ahead and then idles leaves the
  # previous refresh token usable for as long. Set a limit to treat a refresh token
  # presented again after it as reused (`invalid_grant`). Each refresh then looks
  # tokens up by `previous_refresh_token`: an install that added the column before
  # this option existed should add an index on (previous_refresh_token, created_at).
  #
  # refresh_token_transition_period 60.seconds

  # Provide support for an owner to be assigned to each registered application (disabled by default)
  # Optional parameter confirmation: true (default: false) if you want to enforce ownership of
  # a registered application
  # NOTE: you must also run the rails g doorkeeper:application_owner generator
  # to provide the necessary support
  #
  # enable_application_owner confirmation: false

  # Define access token scopes for your provider
  # For more information go to
  # https://doorkeeper.gitbook.io/guides/ruby-on-rails/scopes
  #
  # default_scopes  :public
  # optional_scopes :write, :update

  # Allows to restrict only certain scopes for grant_type.
  # By default, all the scopes will be available for all the grant types.
  #
  # Keys to this hash should be the name of grant_type and
  # values should be the array of scopes for that grant type.
  # Note: scopes should be from configured_scopes (i.e. default or optional)
  #
  # scopes_by_grant_type password: [:write], client_credentials: [:update]

  # Forbids creating/updating applications with arbitrary scopes that are
  # not in configuration, i.e. +default_scopes+ or +optional_scopes+.
  # (disabled by default)
  #
  # enforce_configured_scopes

  # Configure the OAuth client authentication methods (RFC 6749 §2.3) Doorkeeper
  # will accept and the order in which they are tried. By default it accepts
  # HTTP Basic auth (`client_secret_basic`), credentials in the request body
  # (`client_secret_post`), and public clients with no secret (`none`).
  # Check out https://github.com/doorkeeper-gem/doorkeeper/wiki/Changing-how-clients-are-authenticated
  # for more information on customization
  #
  # client_authentication %i[client_secret_basic client_secret_post none]
  #
  # The legacy `client_credentials` option is deprecated; `:from_basic` and
  # `:from_params` are automatically mapped to `:client_secret_basic` and
  # `:client_secret_post`.
  #
  # A `private_key_jwt` method (RFC 7523 / OIDC Core §9) is also registered
  # but not enabled by default — add it to the list above to accept it. It
  # requires the `jwt` gem (>= 2.7) in your bundle, and verifies assertions
  # against the client's published public keys: `jwks` / `jwks_uri`
  # attributes you define on your Application model (Doorkeeper does not add
  # these columns itself). Assertions must carry iss = sub =
  # client_id, an aud of your `issuer` (or the token endpoint URL), a bounded
  # exp (at most 1 hour ahead), a kid header, and a single-use jti of at most
  # 255 characters.
  #
  # jti replay is tracked in process-local memory by default (bounded at
  # 10 000 entries, each held at most 1 hour), so an assertion replayed to a
  # different server process is not caught. To share the tracking across
  # processes, supply your own store (e.g. backed by Redis):
  #
  # private_key_jwt_replay_guard MyRedisReplayGuard.new
  #
  # JWK Sets fetched from a `jwks_uri` are cached in process-local memory
  # for 60 seconds; to change the TTL or share the cache across processes:
  #
  # private_key_jwt_jwks_cache Doorkeeper::DocumentCache.new(ttl: 300)
  #
  # The accepted audiences are built from your `issuer` or from Rails'
  # `default_url_options`, never from the request's Host header - the audience
  # is what tells your server apart from another one, so it cannot come from a
  # value the caller controls. Set at least one of them: with neither
  # configured no audience is acceptable and every assertion is refused
  # (Doorkeeper says so in the log at boot).
  #
  # A client's `jwks_uri` is fetched with a hardened HTTP client (HTTPS
  # only, no redirects, hosts resolving to RFC 6890 special-use addresses
  # refused), so a jwks_uri on a private network or on localhost is refused
  # even though you configured it yourself; inline `jwks` has no such
  # restriction.
  #
  # client_authentication %i[client_secret_basic client_secret_post none private_key_jwt]

  # Change the way access token is authenticated from the request object.
  # By default it retrieves first from the `HTTP_AUTHORIZATION` header, then
  # falls back to the `:access_token` or `:bearer_token` params from the `params` object.
  # Check out https://github.com/doorkeeper-gem/doorkeeper/wiki/Changing-how-clients-are-authenticated
  # for more information on customization
  #
  # RFC 6750 §2 defines three transmission methods and forbids a client from
  # using more than one of them per request, so a request presenting a token
  # through two of the built-in methods is refused with `invalid_request`
  # (400). What §2 forbids is the second method, not a disagreement between
  # the two, so repeating the same token across methods is refused as well.
  # The form-encoded body (§2.2) and the URI query (§2.3) count as two methods
  # even though Rails and Rack merge them into a single `params` hash, so
  # `access_token` carried by both is refused too.
  #
  # A custom callable extractor sits outside that check and keeps the
  # historical first-wins selection — the same boundary client authentication
  # draws around the legacy `client_credentials` callable extractors. If you
  # configure one, a request presenting one token through it and a different
  # token through a built-in method is served under whichever comes first in
  # this list, and the other is discarded, so make sure the layers in front of
  # Doorkeeper agree with this list about which one authorizes the request.
  #
  # access_token_methods :from_bearer_authorization, :from_access_token_param, :from_bearer_param

  # Forces the usage of the HTTPS protocol in non-native redirect uris (enabled
  # by default in non-development environments). OAuth2 delegates security in
  # communication to the HTTPS protocol so it is wise to keep this enabled.
  #
  # Callable objects such as proc, lambda, block or any object that responds to
  # #call can be used in order to allow conditional checks (to allow non-SSL
  # redirects to localhost for example).
  #
  # force_ssl_in_redirect_uri !Rails.env.development?
  #
  # force_ssl_in_redirect_uri { |uri| uri.host != 'localhost' }

  # Accept http redirect uris on the loopback interface (127.0.0.0/8, [::1] and
  # localhost) even where force_ssl_in_redirect_uri requires HTTPS, as RFC 8252
  # Section 7.3 allows for native apps (CLIs, desktop apps), also in client ID
  # metadata documents. Loopback uris then pass before force_ssl_in_redirect_uri
  # is consulted, so a callable given to it is not asked about them. Off by default.
  # Active Record only for now: with an ORM extension that has its own redirect
  # uri validator (Sequel), use a force_ssl_in_redirect_uri block instead.
  #
  # allow_http_loopback_redirect_uris true

  # Specify what redirect URI's you want to block during Application creation.
  # Any redirect URI is allowed by default.
  #
  # Redirect URIs with a script scheme (`javascript`, `vbscript`, `data`) are
  # always rejected, regardless of this option.
  #
  # You can use this option in order to forbid URI's of a particular host
  # for example.
  #
  # forbid_redirect_uri { |uri| uri.host == 'example.com' }

  # Allows to set blank redirect URIs for Applications in case Doorkeeper configured
  # to use URI-less OAuth grant flows like Client Credentials or Resource Owner
  # Password Credentials. The option is on by default and checks configured grant
  # types, but you **need** to manually drop `NOT NULL` constraint from `redirect_uri`
  # column for `oauth_applications` database table.
  #
  # You almost certainly do not want to change this. There are very, very few cases
  # where you want to change this configuration value.
  #
  # You can completely disable this feature with:
  #
  # allow_blank_redirect_uri false
  #
  # Or you can define your custom check:
  #
  # allow_blank_redirect_uri do |grant_flows, client|
  #   client.superapp?
  # end

  # Specify how authorization errors should be handled.
  # By default, doorkeeper renders json errors when access token
  # is invalid, expired, revoked or has invalid scopes.
  #
  # If you want to render error response yourself (i.e. rescue exceptions),
  # set +handle_auth_errors+ to `:raise` and rescue Doorkeeper::Errors::InvalidToken
  # or following specific errors:
  #
  #   Doorkeeper::Errors::TokenForbidden, Doorkeeper::Errors::TokenExpired,
  #   Doorkeeper::Errors::TokenRevoked, Doorkeeper::Errors::TokenUnknown
  #
  # One more can reach your rescue: a request that transmits an access token by
  # more than one method (RFC 6750 §2 forbids it) is refused as invalid_request
  # rather than invalid_token, and raises
  #
  #   Doorkeeper::Errors::InvalidRequest
  #
  # That one is a sibling of Doorkeeper::Errors::InvalidToken, not a subclass,
  # so an existing `rescue Doorkeeper::Errors::InvalidToken` does not cover it.
  # Rescue it explicitly, or rescue their common parent
  # Doorkeeper::Errors::BaseResponseError, to handle both.
  #
  # handle_auth_errors :raise
  #
  # If you want to redirect back to the client application in accordance with
  # https://datatracker.ietf.org/doc/html/rfc6749#section-4.1.2.1, you can set
  # +handle_auth_errors+ to :redirect
  #
  # handle_auth_errors :redirect

  # Customize token introspection response.
  # Allows to add your own fields to default one that are required by the OAuth spec
  # for the introspection response. It could be `sub`, `aud` and so on.
  # This configuration option can be a proc, lambda or any Ruby object responds
  # to `.call` method and result of it's invocation must be a Hash.
  #
  # custom_introspection_response do |token, context|
  #   {
  #     "sub": "Z5O3upPC88QrAjx00dis",
  #     "aud": "https://protected.example.net/resource",
  #     "username": User.find(token.resource_owner_id).username
  #   }
  # end
  #
  # or
  #
  # custom_introspection_response CustomIntrospectionResponder

  # Specify what grant flows are enabled in array of Strings. The valid
  # strings and the flows they enable are:
  #
  # "authorization_code" => Authorization Code Grant Flow
  # "implicit"           => Implicit Grant Flow
  # "password"           => Resource Owner Password Credentials Grant Flow
  # "client_credentials" => Client Credentials Grant Flow
  #
  # If not specified, Doorkeeper enables authorization_code and
  # client_credentials.
  #
  # The Refresh Token Grant Flow ("refresh_token") doesn't need to be listed
  # here: it is enabled automatically when +use_refresh_token+ is configured.
  #
  # implicit and password grant flows have risks that you should understand
  # before enabling:
  #   https://datatracker.ietf.org/doc/html/rfc6819#section-4.4.2
  #   https://datatracker.ietf.org/doc/html/rfc6819#section-4.4.3
  #
  # grant_flows %w[authorization_code client_credentials]

  # Allows to customize OAuth grant flows that +each+ application support.
  # You can configure a custom block (or use a class respond to `#call`) that must
  # return `true` in case Application instance supports requested OAuth grant flow
  # during the authorization request to the server. This configuration +doesn't+
  # set flows per application, it only allows to check if application supports
  # specific grant flow.
  #
  # For example you can add an additional database column to `oauth_applications` table,
  # say `t.array :grant_flows, default: []`, and store allowed grant flows that can
  # be used with this application there. Then when authorization requested Doorkeeper
  # will call this block to check if specific Application (passed with client_id and/or
  # client_secret) is allowed to perform the request for the specific grant type
  # (authorization, password, client_credentials, etc).
  #
  # Example of the block:
  #
  #   ->(flow, client) { client.grant_flows.include?(flow) }
  #
  # In case this option invocation result is `false`, Doorkeeper server returns
  # :unauthorized_client error and stops the request.
  #
  # A public (non-confidential) application is refused the client credentials
  # grant without the block being asked, unless
  # allow_client_credentials_grant_for_public_clients is set.
  #
  # @param allow_grant_flow_for_client [Proc] Block or any object respond to #call
  # @return [Boolean] `true` if allow or `false` if forbid the request
  #
  # allow_grant_flow_for_client do |grant_flow, client|
  #   # `grant_flows` is an Array column with grant
  #   # flows that application supports
  #
  #   client.grant_flows.include?(grant_flow)
  # end

  # If you need arbitrary Resource Owner-Client authorization you can enable this option
  # and implement the check your need. Config option must respond to #call and return
  # true in case resource owner authorized for the specific application or false in other
  # cases.
  #
  # By default all Resource Owners are authorized to any Client (application).
  #
  # authorize_resource_owner_for_client do |client, resource_owner|
  #   resource_owner.admin? || client.owners_allowlist.include?(resource_owner)
  # end

  # Allows additional data fields to be sent while granting access to an application,
  # and for this additional data to be included in subsequently generated access tokens.
  # The 'authorizations/new' page will need to be overridden to include this additional data
  # in the request params when granting access. The access grant and access token models
  # will both need to respond to these additional data fields, and have a database column
  # to store them in.
  #
  # Example:
  # You have a multi-tenanted platform and want to be able to grant access to a specific
  # tenant, rather than all the tenants a user has access to. You can use this config
  # option to specify that a ':tenant_id' will be passed when authorizing. This tenant_id
  # will be included in the access tokens. When a request is made with one of these access
  # tokens, you can check that the requested data belongs to the specified tenant.
  #
  # Default value is an empty Array: []
  # custom_access_token_attributes [:tenant_id]

  # Hook into the strategies' request & response life-cycle in case your
  # application needs advanced customization or logging:
  #
  # before_successful_strategy_response do |request|
  #   puts "BEFORE HOOK FIRED! #{request}"
  # end
  #
  # after_successful_strategy_response do |request, response|
  #   puts "AFTER HOOK FIRED! #{request}, #{response}"
  # end

  # Hook into Authorization flow in order to implement Single Sign Out
  # or add any other functionality. Inside the block you have an access
  # to `controller` (authorizations controller instance) and `context`
  # (Doorkeeper::OAuth::Hooks::Context instance) which provides pre auth
  # or auth objects with issued token based on hook type (before or after).
  #
  # before_successful_authorization do |controller, context|
  #   Rails.logger.info(controller.request.params.inspect)
  #
  #   Rails.logger.info(context.pre_auth.inspect)
  # end
  #
  # after_successful_authorization do |controller, context|
  #   controller.session[:logout_urls] <<
  #     Doorkeeper::Application
  #       .find_by(controller.request.params.slice(:redirect_uri))
  #       .logout_uri
  #
  #   Rails.logger.info(context.auth.inspect)
  #   Rails.logger.info(context.issued_token)
  # end

  # Under some circumstances you might want to have applications auto-approved,
  # so that the user skips the authorization step.
  # For example if dealing with a trusted application.
  #
  # skip_authorization do |resource_owner, client|
  #   client.superapp? or resource_owner.admin?
  # end

  # Configure custom constraints for the Token Introspection request.
  # By default this configuration option allows to introspect a token by another
  # token of the same application, OR to introspect the token that belongs to
  # authorized client (from authenticated client) OR when token doesn't
  # belong to any client (public token). Otherwise requester has no access to the
  # introspection and it will return response as stated in the RFC.
  #
  # Block arguments:
  #
  # @param token [Doorkeeper::AccessToken]
  #   token to be introspected
  #
  # @param authorized_client [Doorkeeper::Application]
  #   authorized client (if request is authorized using Basic auth with
  #   Client Credentials for example)
  #
  # @param authorized_token [Doorkeeper::AccessToken]
  #   Bearer token used to authorize the request
  #
  # In case the block returns `nil` or `false` introspection responses with 401 status code
  # when using authorized token to introspect, or you'll get 200 with { "active": false } body
  # when using authorized client to introspect as stated in the
  # RFC 7662 section 2.2. Introspection Response.
  #
  # Using with caution:
  # Keep in mind that these three parameters pass to block can be nil as following case:
  #  `authorized_client` is nil if and only if `authorized_token` is present, and vice versa.
  #  `token` will be nil if and only if `authorized_token` is present.
  # So remember to use `&` or check if it is present before calling method on
  # them to make sure you doesn't get NoMethodError exception.
  #
  # You can define your custom check:
  #
  # allow_token_introspection do |token, authorized_client, authorized_token|
  #   if authorized_token
  #     # customize: require `introspection` scope
  #     authorized_token.application == token&.application ||
  #       authorized_token.scopes.include?("introspection")
  #   elsif token.application
  #     # `protected_resource` is a new database boolean column, for example
  #     authorized_client == token.application || authorized_client.protected_resource?
  #   else
  #     # public token (when token.application is nil, token doesn't belong to any application)
  #     true
  #   end
  # end
  #
  # Or you can completely disable any token introspection:
  #
  # allow_token_introspection false
  #
  # If you need to block the request at all, then configure your routes.rb or web-server
  # like nginx to forbid the request.

  # WWW-Authenticate Realm (default: "Doorkeeper").
  #
  # realm "Doorkeeper"

  # OAuth 2.0 Authorization Server Metadata (RFC 8414).
  #
  # Doorkeeper exposes an authorization server metadata document at
  # `/.well-known/oauth-authorization-server`, built from the configuration
  # above. The two options below let you customize that document.
  #
  # `issuer` is the authorization server's issuer identifier. When left as nil
  # (the default) the request base URL is used for the metadata `issuer` field
  # only. Note the asymmetry: RFC 9207 below is gated on an explicitly
  # configured issuer, so leaving it nil still advertises a metadata `issuer`
  # (the base URL) while `authorization_response_iss_parameter_supported` stays
  # false and no `iss` parameter is emitted.
  #
  # Configuring an issuer also enables RFC 9207 (Authorization Server Issuer
  # Identification): the `iss` parameter is added to the authorization
  # responses redirected back to the client - both successful responses and
  # error responses such as access_denied - and advertised via the
  # `authorization_response_iss_parameter_supported` metadata field. Clients
  # that parse the authorization redirect will start seeing this parameter.
  # Per RFC 8414 and RFC 9207 the value should be an https URL with no query or
  # fragment; a non-compliant value logs a warning at boot but is still used.
  # Prefer a host-only issuer: Doorkeeper serves its metadata only at the root
  # /.well-known/oauth-authorization-server, so a path-bearing issuer (e.g.
  # https://auth.example.com/tenant) is not discoverable by RFC 8414 clients and
  # also logs a warning.
  #
  # issuer "https://auth.example.com"
  #
  # `custom_metadata` is a Hash that is merged into the metadata response. Use
  # it to advertise additional or non-default metadata fields, for example a
  # `userinfo_endpoint` (which Doorkeeper itself does not advertise) when
  # pairing with an OpenID Connect extension.
  #
  # The merge happens last, so it can also override computed fields - including
  # `authorization_response_iss_parameter_supported`, which Doorkeeper derives
  # from whether `issuer` is set. Overriding a computed field is allowed but is
  # your responsibility to keep consistent with the server's actual behaviour
  # (e.g. don't advertise iss support as true if no `issuer` is configured).
  #
  # custom_metadata(
  #   userinfo_endpoint: "https://auth.example.com/oauth/userinfo",
  # )

  # Resource Indicators for OAuth 2.0 (RFC 8707)
  #
  # When configured with a callable, enables RFC 8707 support. The callable
  # receives an array of resource indicator URIs and the OAuth client, and must
  # return true if the resources are acceptable, or false to reject with
  # `invalid_target`.
  #
  # Clients may then include one or more `resource` parameters in authorization
  # and token requests to signal which protected resource(s) they intend to
  # access. The authorization server will:
  #   - Validate resource URIs (must be absolute, no fragment)
  #   - Store resource indicators on grants and tokens
  #   - Enforce subset restrictions on token/refresh requests
  #   - Include `aud` in token introspection responses
  #
  # NOTE: RFC 8707 specifies repeated query parameters (?resource=…&resource=…)
  # for multiple values, but Rack collapses repeated keys to the last value.
  # Clients must use the Rails bracket syntax (resource[]=…&resource[]=…) to
  # send multiple resource indicators. A single resource=… works as-is.
  #
  # To use this feature, first run `rails generate doorkeeper:resource_indicators`
  # to add the required `resource` column to the access grants and tokens tables.
  #
  # resource_indicator_validator ->(resource_indicators, client) {
  #   allowed = %w[https://api.example.com/ https://calendar.example.com/]
  #   resource_indicators.all? { |r| allowed.include?(r) }
  # }

  # Require the `resource` parameter (RFC 8707 leaves it optional): an
  # authorization request, or a client credentials or password token request,
  # that names no resource is refused with `invalid_target`. Exchanging an
  # authorization code and refreshing a token may still omit it when the grant
  # or the refreshed token has resources, which then apply; one issued without
  # any (before this was set) has to name a resource. Needs
  # resource_indicator_validator. The MCP authorization spec requires clients
  # to send `resource` (disabled by default).
  #
  # require_resource_indicator true

  # OAuth 2.0 Demonstrating Proof of Possession (DPoP) (RFC 9449)
  #
  # DPoP is a sender-constraining mechanism that binds access tokens to a
  # client's cryptographic key pair. Unlike a bearer token, possession of a
  # DPoP-bound access token alone isn't enough to use it -- the client must also
  # prove possession of the corresponding private key. Doorkeeper covers both
  # halves: issuing DPoP-bound access tokens (authorization server) and
  # enforcing the key binding when authenticating (resource server).
  #
  # This is a minimally spec-compliant implementation. It intentionally omits a
  # few optional parts of the spec:
  #   - no `jti` tracking to prevent DPoP proof replays (section 11.1)
  #   - no server-provided nonces to prevent pre-generated proofs (section 8)
  #   - no authorization code binding to a DPoP key (section 10)
  #
  # DPoP support is enabled by adding the `dpop_jkt` column to the access token
  # model. Existing installations are unchanged unless you run
  # `rails generate doorkeeper:dpop` and apply the generated migration. Once
  # the column exists, Doorkeeper's built-in grant flows automatically honor
  # valid DPoP proofs; the options below only customize or require that behavior.
  #
  # DPoP proof validation requires the `jwt` gem. It is only required at runtime
  # once DPoP is enabled.
  #
  # Resource-server enforcement works by prepending `:from_dpop_authorization`
  # to `access_token_methods`. Doorkeeper does this automatically only when
  # you rely on the default `access_token_methods`. If you set that option
  # explicitly (see above), you must prepend `:from_dpop_authorization`
  # yourself.
  #
  # Require every token request to include a valid DPoP proof, ensuring newly
  # issued access tokens are DPoP-bound (disabled by default). This applies
  # when Doorkeeper acts as an authorization server. Resource-server
  # enforcement is configured separately via `access_token_methods` or
  # `doorkeeper_authorize!(dpop: :required)`.
  #
  # This only covers tokens issued through `find_or_create_access_token` /
  # `dpop_token_attributes` (every built-in grant, plus custom grants that use
  # them). A custom grant that calls `AccessToken.create_for` directly bypasses
  # the check and can still issue Bearer tokens.
  #
  # force_dpop
  #
  # Clock skew, in seconds, tolerated when validating a proof's `iat` claim.
  # Defaults to 300.
  #
  # dpop_iat_leeway 300
  #
  # Asymmetric JWS algorithms accepted for DPoP proof signatures.
  # Defaults to %w[ES256 PS256]. Must be a subset of the algorithms supported by
  # Doorkeeper: RS256/384/512, PS256/384/512, and ES256/384/512. Unsupported
  # values are rejected and the default is used instead.
  #
  # dpop_signature_algorithms %w[ES256 PS256]
end
