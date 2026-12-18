# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Revoke Token Flow" do
  before do
    Doorkeeper.configure { orm DOORKEEPER_ORM }
  end

  let(:private_client_application) { FactoryBot.create :application }
  let(:public_client_application) { FactoryBot.create :application, confidential: false }
  let(:resource_owner) { User.create!(name: "John", password: "sekret") }

  context "with authenticated, confidential OAuth 2.0 client/application" do
    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: private_client_application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    let(:headers) do
      client_id = private_client_application.uid
      client_secret = private_client_application.secret
      credentials = Base64.encode64("#{client_id}:#{client_secret}")
      { "HTTP_AUTHORIZATION" => "Basic #{credentials}" }
    end

    it "revokes the access token provided" do
      post revocation_token_endpoint_url, params: { token: access_token.token }, headers: headers

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "revokes the refresh token provided" do
      post revocation_token_endpoint_url, params: { token: access_token.refresh_token, token_type_hint: "refresh_token" }, headers: headers

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "treats an authorization code as unknown and leaves it exchangeable" do
      grant = FactoryBot.create(
        :access_grant,
        application: private_client_application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        scopes: "",
      )

      post revocation_token_endpoint_url, params: { token: grant.token }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(json_response).to eq({})

      post token_endpoint_url, params: token_endpoint_params(code: grant.token, client: private_client_application)

      expect(response).to have_http_status(:ok)
      expect(json_response["access_token"]).to be_present
    end

    context "with invalid token to revoke" do
      it "does not revoke any tokens and must respond with success" do
        expect do
          post revocation_token_endpoint_url,
               params: { token: "I_AM_AN_INVALID_TOKEN" },
               headers: headers
        end.not_to(change { Doorkeeper::AccessToken.where(revoked_at: nil).count })

        expect(response).to be_successful
      end
    end

    context "with bad credentials and a valid token" do
      let(:headers) do
        client_id = private_client_application.uid
        credentials = Base64.encode64("#{client_id}:poop")
        { "HTTP_AUTHORIZATION" => "Basic #{credentials}" }
      end

      it "challenges the client even when the token is unknown" do
        config_is_set(:realm, 'Example "A\B"')
        post revocation_token_endpoint_url, params: { token: "unknown" }, headers: headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["error"]).to eq("invalid_client")
        expect(response.headers["WWW-Authenticate"]).to eq('Basic realm="Example \"A\\\\B\""')
      end

      it "challenges the client without revoking the token" do
        post revocation_token_endpoint_url, params: { token: access_token.token }, headers: headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["error"]).to eq("invalid_client")
        expect(response.headers["WWW-Authenticate"]).to eq('Basic realm="Doorkeeper"')
        expect(access_token.reload).not_to be_revoked
      end
    end

    context "with no credentials and a valid token" do
      it "rejects the request without revoking the token" do
        post revocation_token_endpoint_url, params: { token: access_token.token }

        expect(response).to have_http_status(:bad_request)
        expect(json_response["error"]).to eq("invalid_client")
        expect(response.headers["WWW-Authenticate"]).to be_nil
        expect(access_token.reload).not_to be_revoked
      end
    end

    context "with credentials in the request body (client_secret_post)" do
      it "rejects a bad secret without an HTTP challenge" do
        post revocation_token_endpoint_url,
             params: { client_id: private_client_application.uid, client_secret: "wrong", token: access_token.token }

        expect(response).to have_http_status(:bad_request)
        expect(json_response["error"]).to eq("invalid_client")
        expect(response.headers["WWW-Authenticate"]).to be_nil
        expect(access_token.reload).not_to be_revoked
      end

      it "revokes the access token provided" do
        post revocation_token_endpoint_url,
             params: {
               client_id: private_client_application.uid,
               client_secret: private_client_application.secret,
               token: access_token.token,
             }

        expect(response).to be_successful
        expect(access_token.reload).to be_revoked
      end
    end

    context "with credentials in the query string" do
      it "does not authenticate the client and does not revoke the token (RFC 6749 §2.3.1)" do
        query = build_query(
          client_id: private_client_application.uid,
          client_secret: private_client_application.secret,
        )

        post "#{revocation_token_endpoint_url}?#{query}", params: { token: access_token.token }

        expect(response).to have_http_status(:bad_request)
        expect(json_response["error"]).to eq("invalid_client")
        expect(access_token.reload).not_to be_revoked
      end
    end

    context "when the request uses more than one client authentication method" do
      it "rejects the request per RFC 6749 §2.3 and does not revoke the token" do
        post revocation_token_endpoint_url,
             params: {
               client_id: private_client_application.uid,
               client_secret: private_client_application.secret,
               token: access_token.token,
             },
             headers: { "HTTP_AUTHORIZATION" => basic_auth_header_for_client(private_client_application) }

        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include(
          "error" => "invalid_request",
          "error_description" => translated_invalid_request_error_message(:multiple_client_auth_methods, nil),
        )
        expect(access_token.reload).not_to be_revoked
      end
    end

    context "with valid token for another client application" do
      let(:other_client_application) { FactoryBot.create :application }
      let(:headers) do
        client_id = other_client_application.uid
        client_secret = other_client_application.secret
        credentials = Base64.encode64("#{client_id}:#{client_secret}")
        { "HTTP_AUTHORIZATION" => "Basic #{credentials}" }
      end

      it "does not revoke the token as it's unauthorized" do
        post revocation_token_endpoint_url, params: { token: access_token.token }, headers: headers

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include("unauthorized_client")
        expect(response.body).to include(I18n.t("doorkeeper.errors.messages.revoke.unauthorized"))
        expect(access_token.reload).not_to be_revoked
      end
    end
  end

  context "with authenticated public OAuth 2.0 client/application" do
    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: nil,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    it "revokes the access token provided" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: access_token.token },
           headers: headers

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "revokes the refresh token provided" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: access_token.refresh_token },
           headers: headers

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "responses with success even for invalid token" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: "dont_exist" },
           headers: headers

      expect(response).to be_successful
    end

    context "with a valid token issued for a confidential client" do
      let(:access_token) do
        FactoryBot.create(
          :access_token,
          application: private_client_application,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
        )
      end

      it "does not revoke the access token provided" do
        post revocation_token_endpoint_url,
             params: { client_id: public_client_application.uid, token: access_token.token }

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include("unauthorized_client")
        expect(response.body).to include(I18n.t("doorkeeper.errors.messages.revoke.unauthorized"))
        expect(access_token.reload).not_to be_revoked
      end

      it "does not revoke the refresh token provided" do
        post revocation_token_endpoint_url,
             params: { client_id: public_client_application.uid, token: access_token.refresh_token }

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include("unauthorized_client")
        expect(response.body).to include(I18n.t("doorkeeper.errors.messages.revoke.unauthorized"))
        expect(access_token.reload).not_to be_revoked
      end
    end
  end

  context "with a token issued to a public client" do
    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: public_client_application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    it "revokes the token when the requesting client matches" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: access_token.token }

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "revokes the refresh token when the requesting client matches" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: access_token.refresh_token, token_type_hint: "refresh_token" }

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "does not revoke the token when the requesting client is a different public client" do
      other_public_client = FactoryBot.create(:application, confidential: false)

      post revocation_token_endpoint_url,
           params: { client_id: other_public_client.uid, token: access_token.token }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include("unauthorized_client")
      expect(access_token.reload).not_to be_revoked
    end

    it "does not revoke the refresh token when the requesting client is a different public client" do
      other_public_client = FactoryBot.create(:application, confidential: false)

      post revocation_token_endpoint_url,
           params: { client_id: other_public_client.uid, token: access_token.refresh_token, token_type_hint: "refresh_token" }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include("unauthorized_client")
      expect(access_token.reload).not_to be_revoked
    end

    it "does not revoke the token when client_id is only in the query string (RFC 6749 §2.3.1)" do
      query = build_query(client_id: public_client_application.uid)

      post "#{revocation_token_endpoint_url}?#{query}", params: { token: access_token.token }

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_client")
      expect(access_token.reload).not_to be_revoked
    end
  end

  # Regression specs for https://github.com/doorkeeper-gem/doorkeeper/issues/1671,
  # fixed by #1744: revoking a refresh token must work even after the access
  # token it is bound to has expired.
  context "with a refresh token bound to an expired access token" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
      end
    end

    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: public_client_application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      ).tap do |token|
        token.update!(created_at: token.created_at - token.expires_in - 1)
      end
    end

    it "revokes the refresh token" do
      post revocation_token_endpoint_url,
           params: {
             client_id: public_client_application.uid,
             token: access_token.refresh_token,
             token_type_hint: "refresh_token",
           }

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end

    it "rejects a refresh attempt made with the revoked refresh token" do
      post revocation_token_endpoint_url,
           params: {
             client_id: public_client_application.uid,
             token: access_token.refresh_token,
             token_type_hint: "refresh_token",
           }

      expect(response).to be_successful

      post refresh_token_endpoint_url,
           params: refresh_token_endpoint_params(
             client_id: public_client_application.uid,
             refresh_token: access_token.refresh_token,
           )

      expect(response).to have_http_status(:bad_request)
      expect(json_response).to include("error" => "invalid_grant")
    end
  end

  context "without client authentication, when skip_client_authentication_for_password_grant is false (the default)" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        skip_client_authentication_for_password_grant false
      end
    end

    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: nil,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    it "does not remove the token and responses with an error" do
      post revocation_token_endpoint_url,
           params: { token: access_token.token },
           headers: headers

      expect(response).not_to be_successful
      expect(access_token.reload).not_to be_revoked
    end
  end

  context "without client authentication, when skip_client_authentication_for_password_grant is true" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        skip_client_authentication_for_password_grant true
      end
    end

    let(:access_token) do
      FactoryBot.create(
        :access_token,
        application: nil,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    it "returns success for an unknown token without client credentials" do
      post revocation_token_endpoint_url, params: { token: "unknown" }

      expect(response).to have_http_status(:ok)
      expect(json_response).to eq({})
    end

    it "still requires a client for a token issued to an application" do
      token = FactoryBot.create(:access_token, application: private_client_application)

      post revocation_token_endpoint_url, params: { token: token.token }

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_client")
      expect(token.reload).not_to be_revoked
    end

    it "revokes the access token provided" do
      post revocation_token_endpoint_url,
           params: { client_id: public_client_application.uid, token: access_token.token },
           headers: headers

      expect(response).to be_successful
      expect(access_token.reload).to be_revoked
    end
  end
end
