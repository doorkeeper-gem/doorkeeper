# frozen_string_literal: true

require "spec_helper"

feature "Authorization Code Flow" do
  background do
    default_scopes_exist :default
    config_is_set(:authenticate_resource_owner) { User.first || redirect_to("/sign_in") }
    client_exists
    create_resource_owner
    sign_in
  end

  scenario "resource owner authorizes the client" do
    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    access_grant_should_exist_for(@client, @resource_owner)

    i_should_be_on_client_callback(@client)

    url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
    url_should_not_have_param("state")
    url_should_not_have_param("error")
    url_should_not_have_param("iss")
  end

  scenario "preserves an empty query parameter in the registered redirect URI" do
    @client.update!(redirect_uri: "https://app.com/callback?tenant=&page=1")
    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    url_should_have_param("tenant", "")
    url_should_have_param("page", "1")
    url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
  end

  # RFC 9207: a successful authorization response carries the issuer when one
  # is configured.
  scenario "resource owner authorizes the client with an issuer configured" do
    config_is_set(:issuer, "https://auth.example.com")

    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    i_should_be_on_client_callback(@client)

    url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
    url_should_have_param("iss", "https://auth.example.com")
  end

  context "when configured to check application supported grant flow" do
    before do
      config_is_set(:allow_grant_flow_for_client, ->(_grant_flow, client) { client.name == "admin" })
    end

    scenario "forbids the request when doesn't satisfy condition" do
      @client.update(name: "sample app")

      visit authorization_endpoint_url(client: @client)

      i_should_see_translated_error_message("unauthorized_client")
    end

    scenario "allows the request when satisfies condition" do
      @client.update(name: "admin")

      visit authorization_endpoint_url(client: @client)
      i_should_not_see_translated_error_message("unauthorized_client")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      create_access_token authorization_code, @client

      access_token_should_exist_for(@client, @resource_owner)

      expect(json_response).to match(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "token_type" => "Bearer",
        "expires_in" => 7200,
        "scope" => "default",
        "created_at" => an_instance_of(Integer),
      )
    end
  end

  context "with grant hashing enabled" do
    include_context "with oob redirect uris allowed"

    background do
      config_is_set(:token_secret_strategy, ::Doorkeeper::SecretStoring::Sha256Hash)
    end

    def authorize(redirect_url)
      @client.redirect_uri = redirect_url
      @client.save!
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      access_grant_should_exist_for(@client, @resource_owner)

      code = current_params["code"]
      expect(code).not_to be_nil

      hashed_code = Doorkeeper::AccessGrant.secret_strategy.transform_secret code
      expect(hashed_code).to eq Doorkeeper::AccessGrant.first.token

      [code, hashed_code]
    end

    scenario "using redirect_url urn:ietf:wg:oauth:2.0:oob" do
      code, hashed_code = authorize("urn:ietf:wg:oauth:2.0:oob")
      expect(code).not_to eq(hashed_code)
      i_should_see "Authorization code:"
      i_should_see code
      i_should_not_see hashed_code
    end

    scenario "using redirect_url urn:ietf:wg:oauth:2.0:oob:auto" do
      code, hashed_code = authorize("urn:ietf:wg:oauth:2.0:oob:auto")
      expect(code).not_to eq(hashed_code)
      i_should_see "Authorization code:"
      i_should_see code
      i_should_not_see hashed_code
    end
  end

  context "with oob redirect uris allowed" do
    include_context "with oob redirect uris allowed"

    scenario "resource owner authorizes using oob url" do
      @client.redirect_uri = "urn:ietf:wg:oauth:2.0:oob"
      @client.save!
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      access_grant_should_exist_for(@client, @resource_owner)

      url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
      i_should_see "Authorization code:"
      i_should_see Doorkeeper::AccessGrant.first.token
    end

    # RFC 9207 scopes the iss parameter to the redirect back to the client. The
    # oob flow shows the code on an authorization server page instead, so iss is
    # not carried even when an issuer is configured.
    scenario "resource owner authorizes using oob url with an issuer configured" do
      config_is_set(:issuer, "https://auth.example.com")
      @client.redirect_uri = "urn:ietf:wg:oauth:2.0:oob"
      @client.save!
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
      url_should_not_have_param("iss")
    end
  end

  scenario "resource owner authorizes the client with state parameter set" do
    visit authorization_endpoint_url(client: @client, state: "return-me")
    click_on "Authorize"
    url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
    url_should_have_param("state", "return-me")
    url_should_not_have_param("code_challenge_method")
  end

  scenario "preserves a state consisting only of spaces" do
    visit "#{authorization_endpoint_url(client: @client)}&state=+%20"
    click_on "Authorize"

    url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
    url_should_have_param("state", "  ")
  end

  scenario "treats an empty state as omitted" do
    visit "#{authorization_endpoint_url(client: @client)}&state="
    click_on "Authorize"

    url_should_not_have_param("state")
  end

  # Regression spec for https://github.com/doorkeeper-gem/doorkeeper/issues/1554
  #
  # RFC 6749 §4.1.2 requires the authorization response to carry the state
  # parameter back to the client exactly as received, however long it is. The
  # resulting Location header size is a reverse-proxy buffer concern (e.g.
  # nginx large_client_header_buffers), not something the authorization server
  # may fix by trimming or re-encoding the value.
  scenario "resource owner authorizes the client with a long state parameter" do
    state = "return-me-#{"x" * 2048}"
    visit authorization_endpoint_url(client: @client, state: state)
    click_on "Authorize"
    url_should_have_param("state", state)
  end

  scenario "resource owner requests an access token without authorization code" do
    create_access_token "", @client

    access_token_should_not_exist

    expect(Doorkeeper::AccessToken.count).to be_zero

    expect(json_response).to match(
      "error" => "invalid_request",
      "error_description" => translated_invalid_request_error_message(:missing_param, :code),
    )
  end

  scenario "resource owner requests an access token with authorization code" do
    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    authorization_code = Doorkeeper::AccessGrant.first.token
    create_access_token authorization_code, @client

    access_token_should_exist_for(@client, @resource_owner)

    expect(json_response).to match(
      "access_token" => Doorkeeper::AccessToken.first.token,
      "token_type" => "Bearer",
      "expires_in" => 7200,
      "scope" => "default",
      "created_at" => an_instance_of(Integer),
    )
  end

  # Regression test for #1693: `reuse_access_token` matches tokens by
  # application, resource owner, scopes and custom token attributes — it does
  # not track which authorization grant produced the token. Exchanging two
  # independently issued grants for the same combination therefore yields one
  # shared access token by design.
  scenario "separate authorization grants share the access token when token reuse is enabled" do
    config_is_set(:reuse_access_token, true)

    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"
    create_access_token Doorkeeper::AccessGrant.first.token, @client
    first_token = json_response.fetch("access_token")

    # A valid matching token now exists, so the second authorization request
    # skips the consent screen and immediately redirects back with a new grant.
    visit authorization_endpoint_url(client: @client)
    i_should_be_on_client_callback(@client)

    second_grant = Doorkeeper::AccessGrant.order(:id).last
    expect(second_grant.token).not_to eq(Doorkeeper::AccessGrant.order(:id).first.token)

    create_access_token second_grant.token, @client

    expect(Doorkeeper::AccessToken.count).to eq(1)
    expect(json_response).to include("access_token" => first_token)
  end

  # RFC 6749 does not define a scope parameter for the authorization_code
  # token request (§4.1.3): access token scopes always come from the
  # authorization grant, and a scope parameter sent to the token endpoint
  # is ignored (see issue #1765).
  context "when a scope parameter is sent to the token endpoint" do
    background do
      optional_scopes_exist :write
      @client.update(scopes: "default write")
    end

    scenario "the token is issued with the grant's scopes, not the requested ones" do
      visit authorization_endpoint_url(client: @client, scope: "default")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      page.driver.post token_endpoint_url, token_endpoint_params(
        code: authorization_code,
        client: @client,
        scope: "write",
      )

      access_token_should_exist_for(@client, @resource_owner)

      expect(Doorkeeper::AccessToken.first.scopes.to_s).to eq("default")
      expect(json_response.fetch("scope")).to eq("default")
    end

    scenario "an unknown scope value is ignored as well" do
      visit authorization_endpoint_url(client: @client, scope: "default")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      page.driver.post token_endpoint_url, token_endpoint_params(
        code: authorization_code,
        client: @client,
        scope: "admin",
      )

      access_token_should_exist_for(@client, @resource_owner)

      expect(Doorkeeper::AccessToken.first.scopes.to_s).to eq("default")
      expect(json_response.fetch("scope")).to eq("default")
    end
  end

  scenario "resource owner requests an access token with authorization code but without secret" do
    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    authorization_code = Doorkeeper::AccessGrant.first.token
    page.driver.post token_endpoint_url, token_endpoint_params(
      code: authorization_code,
      client_id: @client.uid,
      redirect_uri: @client.redirect_uri,
    )

    expect(Doorkeeper::AccessToken.count).to be_zero

    expect(json_response).to match(
      "error" => "invalid_client",
      "error_description" => translated_error_message(:invalid_client),
    )
  end

  scenario "resource owner requests an access token with authorization code but without client id" do
    visit authorization_endpoint_url(client: @client)
    click_on "Authorize"

    authorization_code = Doorkeeper::AccessGrant.first.token
    page.driver.post token_endpoint_url, token_endpoint_params(
      code: authorization_code,
      client_secret: @client.secret,
      redirect_uri: @client.redirect_uri,
    )

    expect(Doorkeeper::AccessToken.count).to be_zero

    expect(json_response).to match(
      "error" => "invalid_client",
      "error_description" => translated_error_message(:invalid_client),
    )
  end

  scenario "silently authorizes if active matching token exists" do
    default_scopes_exist :public, :write

    access_token_exists application: @client,
                        expires_in: 10_000,
                        resource_owner_id: @resource_owner.id,
                        resource_owner_type: @resource_owner.class.name,
                        scopes: "public write"

    visit authorization_endpoint_url(client: @client, scope: "public write")

    response_status_should_be 200
    i_should_not_see "Authorize"
  end

  context "with PKCE" do
    context "when plain" do
      let(:code_challenge) { "a45a9fea-0676-477e-95b1-a40f72ac3cfb" }
      let(:code_verifier) { "a45a9fea-0676-477e-95b1-a40f72ac3cfb" }

      scenario "resource owner authorizes the client with code_challenge parameter set" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "plain",
        )
        click_on "Authorize"

        url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
        url_should_not_have_param("code_challenge_method")
        url_should_not_have_param("code_challenge")
      end

      scenario "mobile app requests an access token with authorization code but not pkce token" do
        visit authorization_endpoint_url(client: @client)
        click_on "Authorize"

        url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
      end

      scenario "mobile app requests an access token with authorization code and plain code challenge method" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "plain",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client, code_verifier

        access_token_should_exist_for(@client, @resource_owner)

        expect(json_response).to match(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "token_type" => "Bearer",
          "expires_in" => 7200,
          "scope" => "default",
          "created_at" => an_instance_of(Integer),
        )
      end

      scenario "mobile app requests an access token with authorization code but without code_verifier" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "plain",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client, nil

        expect(json_response).to match(
          "error" => "invalid_request",
          "error_description" => translated_invalid_request_error_message(:missing_param, :code_verifier),
        )
      end

      scenario "mobile app requests an access token with authorization code with wrong code_verifier" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "plain",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client, "wrong_code_verifier"

        expect(json_response).not_to include("access_token")
        expect(json_response).to match(
          "error" => "invalid_grant",
          "error_description" => translated_error_message(:invalid_grant),
        )
      end
    end

    context "when S256" do
      let(:code_challenge) { "Oz733NtQ0rJP8b04fgZMJMwprn6Iw8sMCT_9bR1q4tA" }
      let(:code_verifier) { "a45a9fea-0676-477e-95b1-a40f72ac3cfb" }

      scenario "resource owner authorizes the client with code_challenge parameter set" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        url_should_have_param("code", Doorkeeper::AccessGrant.first.token)
        url_should_not_have_param("code_challenge_method")
        url_should_not_have_param("code_challenge")
      end

      scenario "mobile app requests an access token with authorization code and S256 code challenge method" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client, code_verifier

        access_token_should_exist_for(@client, @resource_owner)

        expect(json_response).to match(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "token_type" => "Bearer",
          "expires_in" => 7200,
          "scope" => "default",
          "created_at" => an_instance_of(Integer),
        )
      end

      scenario "mobile app requests an access token with authorization code and without secret" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client_id: @client.uid,
          redirect_uri: @client.redirect_uri,
          code_verifier: code_verifier,
        )

        expect(json_response).to match(
          "error" => "invalid_client",
          "error_description" => translated_error_message(:invalid_client),
        )
      end

      scenario "mobile app requests an access token with authorization code and without secret but is marked as not confidential" do
        @client.update_attribute :confidential, false
        visit authorization_endpoint_url(client: @client, code_challenge: code_challenge, code_challenge_method: "S256")
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client_id: @client.uid,
          redirect_uri: @client.redirect_uri,
          code_verifier: code_verifier,
        )

        expect(json_response).to match(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "token_type" => "Bearer",
          "expires_in" => 7200,
          "scope" => "default",
          "created_at" => an_instance_of(Integer),
        )
      end

      scenario "public client gets a capped token when public_client_access_token_expires_in is configured" do
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        @client.update_attribute :confidential, false
        visit authorization_endpoint_url(client: @client, code_challenge: code_challenge, code_challenge_method: "S256")
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client_id: @client.uid,
          redirect_uri: @client.redirect_uri,
          code_verifier: code_verifier,
        )

        expect(json_response).to include(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "expires_in" => 600,
        )
      end

      scenario "public client is not handed back a token that outlives the cap when reuse_access_token is enabled" do
        config_is_set(:reuse_access_token, true)
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        @client.update!(confidential: false)
        # Issued before the cap was configured, for the same owner and scopes.
        legacy_token = FactoryBot.create(
          :access_token,
          application: @client, resource_owner_id: @resource_owner.id, scopes: "default", expires_in: nil,
        )
        visit authorization_endpoint_url(client: @client, code_challenge: code_challenge, code_challenge_method: "S256")
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client_id: @client.uid,
          redirect_uri: @client.redirect_uri,
          code_verifier: code_verifier,
        )

        expect(json_response["access_token"]).not_to eq(legacy_token.token)
        expect(json_response).to include("expires_in" => 600)
      end

      scenario "confidential client keeps its expiry when public_client_access_token_expires_in is configured" do
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        visit authorization_endpoint_url(client: @client, code_challenge: code_challenge, code_challenge_method: "S256")
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client: @client,
          code_verifier: code_verifier,
        )

        expect(json_response).to include(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "expires_in" => 7200,
        )
      end

      scenario "mobile app requests an access token with authorization code but no code verifier" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client

        expect(json_response).not_to include("access_token")
        expect(json_response).to match(
          "error" => "invalid_request",
          "error_description" => translated_invalid_request_error_message(:missing_param, :code_verifier),
        )
      end

      scenario "mobile app requests an access token with authorization code with wrong verifier" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        create_access_token authorization_code, @client, "incorrect-code-verifier"

        expect(json_response).to match(
          "error" => "invalid_grant",
          "error_description" => translated_error_message(:invalid_grant),
        )
      end

      scenario "code_challenge_methhod in token request is totally ignored" do
        visit authorization_endpoint_url(
          client: @client,
          code_challenge: code_challenge,
          code_challenge_method: "S256",
        )
        click_on "Authorize"

        authorization_code = current_params["code"]
        page.driver.post token_endpoint_url, token_endpoint_params(
          code: authorization_code,
          client: @client,
          code_verifier: code_challenge,
          code_challenge_method: "plain",
        )

        expect(json_response).to match(
          "error" => "invalid_grant",
          "error_description" => translated_error_message(:invalid_grant),
        )
      end

      scenario "expects to set code_challenge_method explicitly without fallback" do
        visit authorization_endpoint_url(client: @client, code_challenge: code_challenge)
        expect(page).to have_content("The code_challenge_method must be one of plain, S256.")
      end
    end
  end

  context "when application scopes are present and no scope is passed" do
    background do
      @client.update(scopes: "public write read default")
    end

    scenario "scope is invalid because default scope is different from application scope" do
      default_scopes_exist :admin
      visit authorization_endpoint_url(client: @client)
      response_status_should_be 400
      i_should_not_see "Authorize"
      i_should_see_translated_error_message :invalid_scope
    end

    scenario "access grant have scopes which are common in application scopees and default scopes" do
      default_scopes_exist :public, :write
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"
      access_grant_should_exist_for(@client, @resource_owner)
      access_grant_should_have_scopes :public, :write
    end
  end

  context "with scopes" do
    background do
      default_scopes_exist :public
      optional_scopes_exist :write
    end

    scenario "resource owner authorizes the client with default scopes" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"
      access_grant_should_exist_for(@client, @resource_owner)
      access_grant_should_have_scopes :public
    end

    scenario "an empty scope uses the default scopes" do
      visit "#{authorization_endpoint_url(client: @client)}&scope="
      click_on "Authorize"
      access_grant_should_have_scopes :public
    end

    ["public  write", " public", "public ", " "].each do |scope|
      scenario "rejects #{scope.inspect} before displaying the consent form" do
        config_is_set(:handle_auth_errors, :redirect)
        visit "#{authorization_endpoint_url(client: @client)}&scope=#{CGI.escape(scope)}"

        url_should_have_param "error", "invalid_scope"
        access_grant_should_not_exist
      end
    end

    scenario "resource owner authorizes the client with required scopes" do
      visit authorization_endpoint_url(client: @client, scope: "public write")
      click_on "Authorize"
      access_grant_should_have_scopes :public, :write
    end

    scenario "resource owner authorizes the client with required scopes (without defaults)" do
      visit authorization_endpoint_url(client: @client, scope: "write")
      click_on "Authorize"
      access_grant_should_have_scopes :write
    end

    scenario "new access token matches required scopes" do
      visit authorization_endpoint_url(client: @client, scope: "public write")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      create_access_token authorization_code, @client

      access_token_should_exist_for(@client, @resource_owner)
      access_token_should_have_scopes :public, :write
    end

    scenario "returns new token if scopes have changed" do
      client_is_authorized(@client, @resource_owner, scopes: "public write")
      visit authorization_endpoint_url(client: @client, scope: "public")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      create_access_token authorization_code, @client

      expect(Doorkeeper::AccessToken.count).to be(2)

      expect(json_response).to include("access_token" => Doorkeeper::AccessToken.last.token)
    end

    scenario "resource owner authorizes the client with extra scopes" do
      client_is_authorized(@client, @resource_owner, scopes: "public")
      visit authorization_endpoint_url(client: @client, scope: "public write")
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      create_access_token authorization_code, @client

      expect(Doorkeeper::AccessToken.count).to be(2)

      expect(json_response).to include("access_token" => Doorkeeper::AccessToken.last.token)
      access_token_should_have_scopes :public, :write
    end
  end

  # Regression coverage for #1576, which reported a requested non-default
  # scope being replaced by the configured default scopes. Reproduces the
  # reported configuration: several default scopes, an optional scope
  # requested explicitly, and enforce_configured_scopes enabled.
  context "when a non-default optional scope is requested (#1576)" do
    background do
      default_scopes_exist :read_databases, :read_user, :read_organization
      optional_scopes_exist :write_organization
      config_is_set(:enforce_configured_scopes, true)
    end

    scenario "the grant and the exchanged token carry the requested scope, not the defaults" do
      visit authorization_endpoint_url(client: @client, scope: "write_organization")
      click_on "Authorize"

      access_grant_should_have_scopes :write_organization

      authorization_code = Doorkeeper::AccessGrant.first.token
      create_access_token authorization_code, @client

      access_token_should_exist_for(@client, @resource_owner)
      access_token_should_have_scopes :write_organization
    end
  end

  context "when two requests sent" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
      end

      client_exists
    end

    describe "issuing a refresh token" do
      let(:resource_owner) { FactoryBot.create(:resource_owner) }

      before do
        authorization_code_exists application: @client,
                                  resource_owner_id: resource_owner.id,
                                  resource_owner_type: resource_owner.class.name
      end

      it "second of simultaneous client requests get an error for revoked access token" do
        authorization_code = Doorkeeper::AccessGrant.first.token
        allow_any_instance_of(Doorkeeper::AccessGrant)
          .to receive(:revoked?).and_return(false, true)

        page.driver.post token_endpoint_url, token_endpoint_params(code: authorization_code, client: @client)

        expect(json_response).to match(
          "error" => "invalid_grant",
          "error_description" => translated_error_message(:invalid_grant),
        )
      end
    end
  end

  context "when custom_access_token_attributes are requested through the consent screen" do
    background do
      config_is_set(:custom_access_token_attributes, [:tenant_name])
    end

    scenario "custom attributes are carried through the consent form into the grant and token" do
      visit "#{authorization_endpoint_url(client: @client)}&tenant_name=alpha"
      click_on "Authorize"

      access_grant_should_exist_for(@client, @resource_owner)

      grant = Doorkeeper::AccessGrant.first
      expect(grant.tenant_name).to eq("alpha")

      create_access_token grant.token, @client

      access_token = Doorkeeper::AccessToken.find_by(token: json_response["access_token"])
      expect(access_token.tenant_name).to eq("alpha")
    end

    scenario "consent form omits custom attribute fields when none are supplied" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      access_grant_should_exist_for(@client, @resource_owner)
      expect(Doorkeeper::AccessGrant.first.tenant_name).to be_nil
    end
  end

  context "when custom_access_token_attributes are configured" do
    let(:resource_owner) { FactoryBot.create(:resource_owner) }
    let(:client) { client_exists }
    let(:grant) do
      authorization_code_exists(
        application: client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        tenant_name: "Tenant 1",
      )
    end

    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        custom_access_token_attributes [:tenant_name]
      end
    end

    it "copies custom attributes from the grant into the token" do
      page.driver.post token_endpoint_url, token_endpoint_params(code: grant.token, client: client)

      access_token = Doorkeeper::AccessToken.find_by(token: json_response["access_token"])
      expect(access_token.tenant_name).to eq("Tenant 1")
    end
  end

  context "when using dpop" do
    scenario "resource owner requests an access token with valid dpop proof" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      with_dpop_proof_header(htm: "POST", htu: "http://www.example.com/oauth/token")
      create_access_token authorization_code, @client

      access_token_should_exist_for(@client, @resource_owner)

      expect(json_response).to match(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "token_type" => "DPoP",
        "expires_in" => 7200,
        "scope" => "default",
        "created_at" => an_instance_of(Integer),
      )
    end

    scenario "resource owner requests an access token with an invalid dpop proof" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      with_dpop_proof_header(htm: "X", htu: "X")
      create_access_token authorization_code, @client

      access_token_should_not_exist

      response_status_should_be(400)
      expect(json_response).to match(
        "error" => "invalid_dpop_proof",
        "error_description" => translated_error_message(:invalid_dpop_proof),
      )
    end

    scenario "resource owner requests an access token with an empty dpop proof" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      with_header "DPoP", ""
      create_access_token authorization_code, @client

      access_token_should_not_exist

      response_status_should_be(400)
      expect(json_response).to match(
        "error" => "invalid_dpop_proof",
        "error_description" => translated_error_message(:invalid_dpop_proof),
      )
    end

    scenario "reports invalid_client, not invalid_dpop_proof, when both the secret and dpop proof are invalid" do
      visit authorization_endpoint_url(client: @client)
      click_on "Authorize"

      authorization_code = Doorkeeper::AccessGrant.first.token
      with_dpop_proof_header(htm: "X", htu: "X")
      page.driver.post token_endpoint_url,
                       token_endpoint_params(code: authorization_code, client: @client, client_secret: "wrong-secret")

      access_token_should_not_exist

      response_status_should_be(401)
      expect(json_response).to include("error" => "invalid_client")
    end

    context "when dpop is not supported" do
      before { allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false) }

      scenario "does not build a dpop proof, so the optional jwt gem is never required" do
        expect(Doorkeeper::OAuth::DPoPProof).not_to receive(:new)

        visit authorization_endpoint_url(client: @client)
        click_on "Authorize"

        authorization_code = Doorkeeper::AccessGrant.first.token
        create_access_token authorization_code, @client

        access_token_should_exist_for(@client, @resource_owner)
      end

      scenario "resource owner requests an access token with valid dpop proof" do
        visit authorization_endpoint_url(client: @client)
        click_on "Authorize"

        authorization_code = Doorkeeper::AccessGrant.first.token
        with_dpop_proof_header(htm: "POST", htu: "http://www.example.com/oauth/token")
        create_access_token authorization_code, @client

        access_token_should_exist_for(@client, @resource_owner)

        expect(json_response).to match(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "token_type" => "Bearer",
          "expires_in" => 7200,
          "scope" => "default",
          "created_at" => an_instance_of(Integer),
        )
      end

      scenario "resource owner requests an access token with an invalid dpop proof" do
        visit authorization_endpoint_url(client: @client)
        click_on "Authorize"

        authorization_code = Doorkeeper::AccessGrant.first.token
        with_dpop_proof_header(htm: "X", htu: "X")
        create_access_token authorization_code, @client

        access_token_should_exist_for(@client, @resource_owner)

        response_status_should_be(200)
      end
    end

    context "when dpop is required" do
      before { config_is_set(:force_dpop, true) }

      scenario "resource owner requests an access token without a dpop proof" do
        visit authorization_endpoint_url(client: @client)
        click_on "Authorize"

        authorization_code = Doorkeeper::AccessGrant.first.token
        create_access_token authorization_code, @client

        access_token_should_not_exist

        response_status_should_be(400)
        expect(json_response).to match(
          "error" => "invalid_dpop_proof",
          "error_description" => translated_error_message(:invalid_dpop_proof),
        )
      end
    end
  end
end
