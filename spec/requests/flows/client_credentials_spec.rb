# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Client Credentials Request" do
  let(:client) { FactoryBot.create :application }

  context "with a valid request" do
    it "authorizes the client and returns the token response" do
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers

      expect(json_response).to match(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "token_type" => "Bearer",
        "expires_in" => Doorkeeper.configuration.access_token_expires_in,
        "created_at" => an_instance_of(Integer),
      )
    end

    context "with scopes" do
      before do
        optional_scopes_exist :write
        default_scopes_exist :public
      end

      it "adds the scope to the token an returns in the response" do
        headers = authorization client.uid, client.secret
        params  = { grant_type: "client_credentials", scope: "write" }

        post token_endpoint_url, params: params, headers: headers

        expect(json_response).to include(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "scope" => "write",
        )
      end

      context "when scopes are default" do
        it "adds the scope to the token an returns in the response" do
          headers = authorization client.uid, client.secret
          params  = { grant_type: "client_credentials", scope: "public" }

          post token_endpoint_url, params: params, headers: headers

          expect(json_response).to include(
            "access_token" => Doorkeeper::AccessToken.first.token,
            "scope" => "public",
          )
        end
      end

      context "when scopes are invalid" do
        it "does not authorize the client and returns the error" do
          headers = authorization client.uid, client.secret
          params  = { grant_type: "client_credentials", scope: "random" }

          post token_endpoint_url, params: params, headers: headers

          expect(response.status).to eq(400)
          expect(json_response).to match(
            "error" => "invalid_scope",
            "error_description" => translated_error_message(:invalid_scope),
          )
        end
      end
    end
  end

  context "when public_client_access_token_expires_in is configured" do
    before do
      config_is_set(:public_client_access_token_expires_in, 10.minutes)
    end

    it "caps the expiry of a token issued to a public client" do
      config_is_set(:allow_client_credentials_grant_for_public_clients, true)
      client.update_attribute :confidential, false

      post token_endpoint_url, params: { grant_type: "client_credentials", client_id: client.uid }

      expect(json_response).to include(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "expires_in" => 600,
      )
    end

    it "keeps the expiry of a token issued to a confidential client" do
      headers = authorization client.uid, client.secret

      post token_endpoint_url, params: { grant_type: "client_credentials" }, headers: headers

      expect(json_response).to include("expires_in" => 7200)
    end
  end

  # RFC 6749 Section 4.4: "The client credentials grant type MUST only be used
  # by confidential clients." A public client is known by its client_id alone.
  context "when the client is public" do
    before do
      client.update!(confidential: false)
    end

    it "refuses a request that names the client by its client_id alone" do
      expect do
        post token_endpoint_url, params: { grant_type: "client_credentials", client_id: client.uid }
      end.not_to change(Doorkeeper::AccessToken, :count)

      expect(response.status).to eq(400)
      expect(json_response).to match(
        "error" => "unauthorized_client",
        "error_description" => translated_error_message(:unauthorized_client),
      )
    end

    it "refuses a request that carries the secret the application still holds" do
      headers = authorization client.uid, client.secret

      expect do
        post token_endpoint_url, params: { grant_type: "client_credentials" }, headers: headers
      end.not_to change(Doorkeeper::AccessToken, :count)

      expect(response.status).to eq(400)
      expect(json_response).to include("error" => "unauthorized_client")
    end

    it "refuses the request whatever allow_grant_flow_for_client answers" do
      config_is_set(:allow_grant_flow_for_client, ->(_grant_flow, _client) { true })

      expect do
        post token_endpoint_url, params: { grant_type: "client_credentials", client_id: client.uid }
      end.not_to change(Doorkeeper::AccessToken, :count)

      expect(response.status).to eq(400)
      expect(json_response).to include("error" => "unauthorized_client")
    end

    context "with allow_client_credentials_grant_for_public_clients" do
      before do
        config_is_set(:allow_client_credentials_grant_for_public_clients, true)
      end

      it "issues a token for the client_id alone" do
        post token_endpoint_url, params: { grant_type: "client_credentials", client_id: client.uid }

        expect(response.status).to eq(200)
        expect(json_response).to include("access_token" => Doorkeeper::AccessToken.first.token)
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "still refuses a client that allow_grant_flow_for_client refuses" do
        config_is_set(:allow_grant_flow_for_client, ->(_grant_flow, _client) { false })

        post token_endpoint_url, params: { grant_type: "client_credentials", client_id: client.uid }

        expect(response.status).to eq(400)
        expect(json_response).to include("error" => "unauthorized_client")
      end
    end
  end

  context "when configured to check application supported grant flow" do
    before do
      Doorkeeper.configuration.instance_variable_set(
        :@allow_grant_flow_for_client,
        ->(_grant_flow, client) { client.name == "admin" },
      )
    end

    scenario "forbids the request when doesn't satisfy condition" do
      client.update(name: "sample app")

      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers

      expect(json_response).to match(
        "error" => "unauthorized_client",
        "error_description" => translated_error_message(:unauthorized_client),
      )
    end

    scenario "allows the request when satisfies condition" do
      client.update(name: "admin")

      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers

      expect(json_response).to match(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "token_type" => "Bearer",
        "expires_in" => 7200,
        "created_at" => an_instance_of(Integer),
      )
    end
  end

  context "when application scopes contain some of the default scopes and no scope is passed" do
    before do
      client.update(scopes: "read write public")
    end

    it "issues new token with one default scope that are present in application scopes" do
      default_scopes_exist :public

      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      expect do
        post token_endpoint_url, params: params, headers: headers
      end.to change { Doorkeeper::AccessToken.count }.by(1)

      token = Doorkeeper::AccessToken.first

      expect(token.application_id).to eq client.id
      expect(json_response).to include(
        "access_token" => token.token,
        "scope" => "public",
      )
    end

    it "issues new token with multiple default scopes that are present in application scopes" do
      default_scopes_exist :public, :read, :update

      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      expect do
        post token_endpoint_url, params: params, headers: headers
      end.to change { Doorkeeper::AccessToken.count }.by(1)

      token = Doorkeeper::AccessToken.first

      expect(token.application_id).to eq client.id
      expect(json_response).to include(
        "access_token" => token.token,
        "scope" => "public read",
      )
    end

    it "forbids the request if the public scope is not present in the application scopes" do
      default_scopes_exist :default

      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers

      expect(json_response).to match(
        "error" => "invalid_scope",
        "error_description" => translated_error_message(:invalid_scope),
      )
    end
  end

  context "when request is invalid" do
    it "returns a matching Basic challenge for failed HTTP Basic authentication (RFC 6749 §5.2)" do
      config_is_set(:realm, 'Example "A\B"')
      post token_endpoint_url, params: { grant_type: "client_credentials" }, headers: authorization(client.uid, "wrong")

      expect(response).to have_http_status(:unauthorized)
      expect(json_response).to include("error" => "invalid_client")
      expect(response.headers["WWW-Authenticate"]).to eq('Basic realm="Example \"A\\\\B\""')
    end

    it "does not authorize the client and returns the error" do
      headers = {}
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers

      expect(response.status).to eq(401)

      expect(json_response).to match(
        "error" => "invalid_client",
        "error_description" => translated_error_message(:invalid_client),
      )
    end
  end

  describe "scope syntax (RFC 6749 §3.3)" do
    let(:headers) { authorization client.uid, client.secret }

    before do
      default_scopes_exist :read
      optional_scopes_exist :write, "read+write"
    end

    ["read\twrite", "read\nwrite", "read\rwrite", "read  write", " read", "read ", " "].each do |scope|
      it "rejects #{scope.inspect} without issuing a token" do
        expect do
          post token_endpoint_url, params: { grant_type: "client_credentials", scope: scope }, headers: headers
        end.not_to change(Doorkeeper::AccessToken, :count)

        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include("error" => "invalid_scope")
      end
    end

    it "uses the default scopes for an empty scope parameter" do
      post token_endpoint_url, params: { grant_type: "client_credentials", scope: "" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(json_response["scope"]).to eq("read")
    end

    it "distinguishes a form-encoded space from a literal plus in a scope token" do
      post token_endpoint_url, params: "grant_type=client_credentials&scope=read+write", headers: headers
      expect(json_response["scope"]).to eq("read write")

      post token_endpoint_url, params: "grant_type=client_credentials&scope=read%2Bwrite", headers: headers
      expect(json_response["scope"]).to eq("read+write")
    end
  end

  context "when the scope parameter is not a string (e.g. scope[a]=b)" do
    it "responds with invalid_request instead of a 500 (RFC 6749 §3.3)" do
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials", scope: { "a" => "b" } }

      post token_endpoint_url, params: params, headers: headers

      expect(response).to have_http_status(:bad_request)
      expect(json_response).to include("error" => "invalid_request")
      expect(json_response["error_description"]).to be_present
    end
  end

  context "when the request uses more than one client authentication method" do
    it "rejects the request per RFC 6749 §2.3" do
      headers = authorization client.uid, client.secret
      params  = {
        grant_type: "client_credentials",
        client_id: client.uid,
        client_secret: client.secret,
      }

      post token_endpoint_url, params: params, headers: headers

      expect(response.status).to eq(400)
      expect(json_response).to match(
        "error" => "invalid_request",
        "error_description" => translated_invalid_request_error_message(:multiple_client_auth_methods, nil),
      )
    end
  end

  context "when the request presents more than one client identity" do
    it "does not authenticate as the Basic client when the body names another client" do
      other_client = FactoryBot.create :application
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials", client_id: other_client.uid }

      expect do
        post token_endpoint_url, params: params, headers: headers
      end.not_to change(Doorkeeper::AccessToken, :count)

      expect(response.status).to eq(401)
      expect(response.headers["WWW-Authenticate"]).to eq('Basic realm="Doorkeeper"')
      expect(json_response).to match(
        "error" => "invalid_client",
        "error_description" => translated_error_message(:invalid_client),
      )
    end

    it "authorizes the client that identifies itself with the same client_id (RFC 7521 §4.2)" do
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials", client_id: client.uid }

      post token_endpoint_url, params: params, headers: headers

      expect(response.status).to eq(200)
      expect(json_response).to include("access_token" => Doorkeeper::AccessToken.first.token)
    end
  end

  context "when revoke_previous_client_credentials_token is true" do
    before do
      allow(Doorkeeper.config).to receive_messages(reuse_access_token: false, revoke_previous_client_credentials_token?: true)
    end

    it "revokes the previous token" do
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials" }

      post token_endpoint_url, params: params, headers: headers
      expect(json_response).to include("access_token" => Doorkeeper::AccessToken.first.token)

      token = Doorkeeper::AccessToken.first

      post token_endpoint_url, params: params, headers: headers
      expect(json_response).to include("access_token" => Doorkeeper::AccessToken.last.token)

      expect(token.reload).to be_revoked
      expect(Doorkeeper::AccessToken.last).not_to be_revoked
    end

    context "with a simultaneous request" do
      let!(:access_token) { FactoryBot.create :access_token, resource_owner_id: nil }

      before do
        allow(Doorkeeper.config.access_token_model).to receive(:matching_token_for) { access_token }
        allow(access_token).to receive(:revoked?).and_return(true)
      end

      it "returns an error" do
        headers = authorization client.uid, client.secret
        params  = { grant_type: "client_credentials" }

        post token_endpoint_url, params: params, headers: headers

        expect(json_response).to match(
          "error" => "invalid_token_reuse",
          "error_description" => translated_error_message(:server_error),
        )
      end
    end
  end

  context "when resource column is missing from the access token table" do
    before do
      config_is_set(:resource_indicator_validator, ->(_indicators, _client) { true })
      allow(Doorkeeper.config.access_token_model).to receive(:resource_indicators_supported?).and_return(false)
    end

    it "returns a spec-compliant server_error instead of the exception message" do
      headers = authorization client.uid, client.secret
      params  = { grant_type: "client_credentials", resource: "https://api.example.com/" }

      post token_endpoint_url, params: params, headers: headers

      expect(response.status).to eq(400)
      expect(json_response["error"]).to eq("server_error")
      expect(json_response["error_description"]).to eq(translated_error_message(:server_error))
      expect(json_response["error"]).not_to include("resource_indicator_validator")
    end
  end

  context "when using dpop" do
    it "authorizes the client and returns the dpop token response if the dpop proof is valid" do
      headers =
        authorization(client.uid, client.secret)
          .merge(dpop(htm: "POST", htu: "http://www.example.com/oauth/token"))

      params = { grant_type: "client_credentials" }

      post "/oauth/token", params: params, headers: headers

      expect(json_response).to match(
        "access_token" => Doorkeeper::AccessToken.first.token,
        "token_type" => "DPoP",
        "expires_in" => Doorkeeper.configuration.access_token_expires_in,
        "created_at" => an_instance_of(Integer),
      )
    end

    it "does not authorize the client and returns the error if the dpop proof is invalid" do
      headers = authorization(client.uid, client.secret).merge(dpop(htm: "X", htu: "X"))
      params  = { grant_type: "client_credentials" }

      post "/oauth/token", params: params, headers: headers

      access_token_should_not_exist

      response_status_should_be(400)
      expect(json_response).to match(
        "error" => "invalid_dpop_proof",
        "error_description" => translated_error_message(:invalid_dpop_proof),
      )
    end

    it "does not authorize the client and returns the error if the dpop proof is empty" do
      headers = authorization(client.uid, client.secret).merge("HTTP_DPOP" => "")
      params  = { grant_type: "client_credentials" }

      post "/oauth/token", params: params, headers: headers

      access_token_should_not_exist

      response_status_should_be(400)
      expect(json_response).to match(
        "error" => "invalid_dpop_proof",
        "error_description" => translated_error_message(:invalid_dpop_proof),
      )
    end

    it "reports invalid_client, not invalid_dpop_proof, when both the secret and dpop proof are invalid" do
      headers = authorization(client.uid, "wrong-secret").merge(dpop(htm: "X", htu: "X"))
      params  = { grant_type: "client_credentials" }

      post "/oauth/token", params: params, headers: headers

      access_token_should_not_exist

      response_status_should_be(401)
      expect(json_response).to match(
        "error" => "invalid_client",
        "error_description" => translated_error_message(:invalid_client),
      )
    end

    context "when dpop is not supported" do
      before { allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false) }

      it "does not build a dpop proof, so the optional jwt gem is never required" do
        expect(Doorkeeper::OAuth::DPoPProof).not_to receive(:new)

        headers = authorization(client.uid, client.secret)
        params  = { grant_type: "client_credentials" }

        post "/oauth/token", params: params, headers: headers

        response_status_should_be(200)
      end

      it "authorizes the client and returns the bearer token response if the dpop proof is valid" do
        headers =
          authorization(client.uid, client.secret)
            .merge(dpop(htm: "POST", htu: "http://www.example.com/oauth/token"))

        params = { grant_type: "client_credentials" }

        post "/oauth/token", params: params, headers: headers

        expect(json_response).to match(
          "access_token" => Doorkeeper::AccessToken.first.token,
          "token_type" => "Bearer",
          "expires_in" => Doorkeeper.configuration.access_token_expires_in,
          "created_at" => an_instance_of(Integer),
        )
      end

      it "authorizes the client validates the request without trying to validate the would be invalid dpop proof" do
        headers = authorization(client.uid, client.secret).merge(dpop(htm: "X", htu: "X"))
        params  = { grant_type: "client_credentials" }

        post "/oauth/token", params: params, headers: headers

        response_status_should_be(200)
      end
    end

    context "when dpop is required" do
      before { config_is_set(:force_dpop, true) }

      it "does not authorize the client and returns the error if the dpop proof is missing" do
        headers = authorization(client.uid, client.secret)
        params  = { grant_type: "client_credentials" }

        post "/oauth/token", params: params, headers: headers

        access_token_should_not_exist

        response_status_should_be(400)
        expect(json_response).to match(
          "error" => "invalid_dpop_proof",
          "error_description" => translated_error_message(:invalid_dpop_proof),
        )
      end
    end
  end

  def authorization(username, password)
    credentials = ActionController::HttpAuthentication::Basic.encode_credentials username, password
    { "HTTP_AUTHORIZATION" => credentials }
  end

  def dpop(**kwargs)
    { "HTTP_DPOP" => build_dpop_proof(**kwargs) }
  end
end
