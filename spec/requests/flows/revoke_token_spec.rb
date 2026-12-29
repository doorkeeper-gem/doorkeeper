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

    # RFC 7009 §2.1: revoking a refresh token SHOULD also invalidate the
    # access tokens based on the same authorization grant. Every refresh
    # creates a new record; the records of one chain share a refresh token
    # family.
    context "when the token was refreshed" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          use_refresh_token
        end
      end

      let!(:other_grant_token) do
        FactoryBot.create(
          :access_token,
          application: private_client_application,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
        )
      end

      def refresh_with(refresh_token)
        post "/oauth/token",
             params: { grant_type: "refresh_token", refresh_token: refresh_token },
             headers: headers
        Doorkeeper::AccessToken.by_refresh_token(json_response.fetch("refresh_token"))
      end

      def chain
        second = refresh_with(access_token.refresh_token)
        third = refresh_with(second.refresh_token)
        [access_token, second, third]
      end

      def access_protected_resource_with(token)
        get "/full_protected_resources", headers: { "HTTP_AUTHORIZATION" => "Bearer #{token}" }
      end

      it "carries one family along the chain, distinct from other grants" do
        family_ids = chain.map { |token| token.reload.refresh_token_family_id }

        expect(family_ids.uniq.size).to eq(1)
        expect(family_ids.first).to be_present
        expect(other_grant_token.refresh_token_family_id).not_to eq(family_ids.first)
      end

      it "revokes every token of the chain when the latest refresh token is revoked" do
        tokens = chain

        post revocation_token_endpoint_url,
             params: { token: tokens.last.refresh_token, token_type_hint: "refresh_token" },
             headers: headers

        expect(response).to be_successful
        expect(tokens.map(&:reload)).to all(be_revoked)
        expect(other_grant_token.reload).not_to be_revoked

        access_protected_resource_with(tokens.first.token)
        expect(response).to have_http_status(:unauthorized)
      end

      it "revokes every token of the chain when an earlier refresh token is revoked" do
        tokens = chain

        post revocation_token_endpoint_url, params: { token: tokens.second.refresh_token }, headers: headers

        expect(tokens.map(&:reload)).to all(be_revoked)
        expect(other_grant_token.reload).not_to be_revoked
      end

      # The previous refresh token is revoked when the access token issued
      # with the next one is first used (`previous_refresh_token`), while the
      # records issued after it along the chain stay live.
      it "revokes every token of the chain when the presented refresh token is already revoked" do
        tokens = chain
        access_protected_resource_with(tokens.second.token)
        expect(tokens.first.reload).to be_revoked

        post revocation_token_endpoint_url,
             params: { token: tokens.first.refresh_token, token_type_hint: "refresh_token" },
             headers: headers

        expect(response).to be_successful
        expect(tokens.map(&:reload)).to all(be_revoked)
        expect(other_grant_token.reload).not_to be_revoked
      end

      # RFC 7009 §2.2: an invalid token is answered with HTTP 200 as well.
      # Replaying the revocation of a family that is already revoked reads
      # like a request for an unknown token and writes nothing.
      it "answers a replayed revocation like an unknown token and revokes nothing more" do
        tokens = chain
        params = { token: tokens.first.refresh_token, token_type_hint: "refresh_token" }

        post revocation_token_endpoint_url, params: params, headers: headers
        revoked_at = tokens.map { |token| token.reload.revoked_at }
        expect(revoked_at).to all(be_present)

        post revocation_token_endpoint_url, params: params.merge(token: "unknown"), headers: headers
        unknown_token_response = [response.status, response.body]

        Timecop.travel(1.hour.from_now) do
          post revocation_token_endpoint_url, params: params, headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect([response.status, response.body]).to eq(unknown_token_response)
        expect(tokens.map { |token| token.reload.revoked_at }).to eq(revoked_at)
        expect(other_grant_token.reload).not_to be_revoked
      end

      # Revoking a token that has not been used yet also revokes the refresh
      # token it was exchanged for, whether families are tracked or not, so
      # the last token of the chain cannot show what is left alone. The two
      # examples below present the second token: nothing but the family
      # links it to the third.
      it "revokes only the record of a presented access token" do
        tokens = chain
        others = tokens.values_at(0, 2)
        revoked_before = others.map { |token| token.reload.revoked_at }

        post revocation_token_endpoint_url, params: { token: tokens.second.token }, headers: headers

        expect(tokens.second.reload).to be_revoked
        expect(others.map { |token| token.reload.revoked_at }).to eq(revoked_before)
      end

      context "without the refresh_token_family_id column" do
        before do
          allow(Doorkeeper::AccessToken).to receive(:refresh_token_family_supported?).and_return(false)
        end

        it "revokes only the record of the presented refresh token" do
          tokens = chain
          others = tokens.values_at(0, 2)
          revoked_before = others.map { |token| token.reload.revoked_at }

          post revocation_token_endpoint_url,
               params: { token: tokens.second.refresh_token, token_type_hint: "refresh_token" },
               headers: headers

          expect(tokens.second.reload).to be_revoked
          expect(others.map { |token| token.reload.revoked_at }).to eq(revoked_before)

          access_protected_resource_with(tokens.last.token)
          expect(response).to be_successful
        end
      end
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
