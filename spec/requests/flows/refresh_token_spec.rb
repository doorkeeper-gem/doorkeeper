# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Refresh Token Flow" do
  before do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      use_refresh_token
    end

    client_exists
  end

  let(:resource_owner) { FactoryBot.create(:resource_owner) }

  describe "issuing a refresh token" do
    before do
      authorization_code_exists application: @client,
                                resource_owner_id: resource_owner.id,
                                resource_owner_type: resource_owner.class.name
    end

    it "client gets the refresh token and refreshes it" do
      post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)

      token = Doorkeeper::AccessToken.first

      expect(json_response).to include(
        "access_token" => token.token,
        "refresh_token" => token.refresh_token,
      )

      expect(@authorization.reload).to be_revoked

      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(client: @client, refresh_token: token.refresh_token)

      new_token = Doorkeeper::AccessToken.last
      expect(json_response).to include(
        "access_token" => new_token.token,
        "refresh_token" => new_token.refresh_token,
      )

      expect(token.token).not_to eq(new_token.token)
      expect(token.refresh_token).not_to eq(new_token.refresh_token)
    end
  end

  describe "refreshing the token" do
    before do
      @token = FactoryBot.create(
        :access_token,
        application: @client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    # Regression spec for https://github.com/doorkeeper-gem/doorkeeper/issues/1663
    #
    # reuse_access_token applies to token issuance (e.g. client_credentials,
    # password), not to the refresh grant. Reusing a matching live token here
    # would return the soon-to-expire token the client is refreshing away
    # from, and a matching token from another rotation chain (another
    # device's session) would hand this client that chain's refresh token —
    # revoking one session would then collaterally break the other.
    it "issues a new access token even when reuse_access_token is enabled" do
      config_is_set :reuse_access_token, true

      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
        client: @client, refresh_token: @token.refresh_token,
      )

      new_token = Doorkeeper::AccessToken.last
      expect(new_token).not_to eq(@token)
      expect(json_response).to include(
        "access_token" => new_token.token,
        "refresh_token" => new_token.refresh_token,
      )
    end

    context "when refresh_token revoked on use" do
      it "client requests a token with refresh token" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
        expect(@token.reload).not_to be_revoked
      end

      it "client requests a token with expired access token" do
        @token.update_attribute :expires_in, -100
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
        expect(@token.reload).not_to be_revoked
      end

      # Regression specs for https://github.com/doorkeeper-gem/doorkeeper/issues/1787
      #
      # Rotation deliberately leaves the previous refresh token usable until
      # the rotated access token is first used at a protected resource
      # (AccessToken#revoke_previous_refresh_token!, pinned from the other
      # side in spec/requests/endpoints/introspection_spec.rb). The grace
      # period lets a client retry a refresh whose response was lost in
      # transit; revoking on the second request would lock such clients out.
      it "accepts the same refresh token again while the rotated access token is unused" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        first_rotation = Doorkeeper::AccessToken.last

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
        expect(Doorkeeper::AccessToken.last).not_to eq(first_rotation)
        expect(@token.reload).not_to be_revoked
      end

      # A refresh token exchanged while stored as plain text is upgraded to
      # its hash when it is presented again after `hash_token_secrets
      # fallback: :plain` was turned on. The token it was exchanged for has
      # to follow it, or its first use no longer finds it to revoke it.
      it "revokes a refresh token exchanged before hashing was enabled once the token it was exchanged for is used" do
        plain_refresh_token = @token.refresh_token
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: plain_refresh_token,
        )
        rotated_access_token = json_response.fetch("access_token")

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          use_refresh_token
          hash_token_secrets fallback: :plain
        end

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: plain_refresh_token,
        )
        expect(response).to be_successful

        get "/full_protected_resources", headers: { "HTTP_AUTHORIZATION" => "Bearer #{rotated_access_token}" }
        expect(response).to be_successful

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: plain_refresh_token,
        )
        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include("error" => "invalid_grant")
      end

      # Until the rotated access token is first used, the previous refresh
      # token stays usable; revoking the rotated one ends that too.
      [
        ["its access token", "access_token", nil],
        ["its refresh token", "refresh_token", "refresh_token"],
      ].each do |presented, key, hint|
        it "refuses the previous refresh token once the rotated one is revoked through #{presented}" do
          post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
            client: @client, refresh_token: @token.refresh_token,
          )
          rotated = json_response.fetch(key)

          post revocation_token_endpoint_url,
               params: { token: rotated, token_type_hint: hint }.compact,
               headers: { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials(@client.uid, @client.secret) }
          expect(response).to be_successful

          post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
            client: @client, refresh_token: @token.refresh_token,
          )
          expect(response).to have_http_status(:bad_request)
          expect(json_response).to include("error" => "invalid_grant")
        end
      end

      # The transition period ends on the rotated token's row, which the
      # revoked-token cleanup deletes once that token is revoked: the
      # previous refresh token has to stay refused without it.
      it "refuses the previous refresh token past the transition period after the cleanup deletes the revoked rotated one" do
        config_is_set :refresh_token_transition_period, 60
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        rotated = json_response.fetch("access_token")

        post revocation_token_endpoint_url,
             params: { token: rotated },
             headers: { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials(@client.uid, @client.secret) }
        expect(response).to be_successful

        Timecop.freeze(Time.current + 61) do
          Doorkeeper::StaleRecordsCleaner.new(Doorkeeper::AccessToken).clean_revoked
          expect(Doorkeeper::AccessToken.by_token(rotated)).to be_nil

          post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
            client: @client, refresh_token: @token.refresh_token,
          )
        end
        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include("error" => "invalid_grant")
      end

      # An install enabling the transition period and hashing with a plain
      # fallback together: the refresh token is upgraded when presented
      # again, and the transition check looks its successor up by the new
      # stored value.
      it "refuses a refresh token past the transition period once hashing with a plain fallback is enabled" do
        config_is_set :refresh_token_transition_period, 60
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(response).to be_successful

        Timecop.freeze(Time.current + 61) do
          post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
            client: @client, refresh_token: @token.refresh_token,
          )
          expect(response).to have_http_status(:bad_request)

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            use_refresh_token
            hash_token_secrets fallback: :plain
            refresh_token_transition_period 60
          end

          post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
            client: @client, refresh_token: @token.refresh_token,
          )
        end
        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include("error" => "invalid_grant")
      end

      # Refresh tokens carry no expiry of their own: expires_in bounds only
      # the access token, so an unused, unrevoked refresh token stays
      # exchangeable no matter how long ago its access token expired.
      it "accepts a refresh token whose access token expired long ago" do
        @token.update_attribute :created_at, 5.years.ago
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
      end
    end

    context "when refresh_token revoked on refresh_token request" do
      before do
        allow(Doorkeeper::AccessToken).to receive(:refresh_token_revoked_on_use?).and_return(false)
      end

      it "client request a token with refresh token" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
        expect(@token.reload).to be_revoked
      end

      it "client request a token with expired access token" do
        @token.update_attribute :expires_in, -100
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )
        expect(json_response).to include(
          "refresh_token" => Doorkeeper::AccessToken.last.refresh_token,
        )
        expect(@token.reload).to be_revoked
      end
    end

    context "with public & private clients" do
      let(:public_client) do
        FactoryBot.create(
          :application,
          confidential: false,
        )
      end

      let(:token_for_private_client) do
        FactoryBot.create(
          :access_token,
          application: @client,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
        )
      end

      let(:token_for_public_client) do
        FactoryBot.create(
          :access_token,
          application: public_client,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
        )
      end

      it "issues a new token without client_secret when refresh token was issued to a public client" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client_id: public_client.uid,
          refresh_token: token_for_public_client.refresh_token,
        )

        new_token = Doorkeeper::AccessToken.last
        expect(json_response).to include(
          "access_token" => new_token.token,
          "refresh_token" => new_token.refresh_token,
        )
      end

      it "returns an error without credentials" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(refresh_token: token_for_private_client.refresh_token)

        expect(json_response).to include("error" => "invalid_grant")
      end

      it "returns an error with wrong credentials" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client_id: "1",
          client_secret: "1",
          refresh_token: token_for_private_client.refresh_token,
        )
        expect(json_response).to match(
          "error" => "invalid_client",
          "error_description" => an_instance_of(String),
        )
      end
    end

    it "client gets an error for invalid refresh token" do
      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(client: @client, refresh_token: "invalid")

      expect(json_response).to match(
        "error" => "invalid_grant",
        "error_description" => an_instance_of(String),
      )
    end

    it "client gets an error for revoked access token" do
      @token.revoke
      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(client: @client, refresh_token: @token.refresh_token)

      expect(json_response).to match(
        "error" => "invalid_grant",
        "error_description" => an_instance_of(String),
      )
    end

    it "second of simultaneous client requests get an error for revoked access token" do
      allow_any_instance_of(Doorkeeper::AccessToken).to receive(:revoked?).and_return(false, true)
      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(client: @client, refresh_token: @token.refresh_token)

      expect(json_response).to match(
        "error" => "invalid_grant",
        "error_description" => an_instance_of(String),
      )
    end
  end

  # Regression specs for https://github.com/doorkeeper-gem/doorkeeper/issues/1771
  #
  # RFC 6749 §6: the refresh token keeps the scope originally granted by the
  # resource owner. A client may narrow the access token it gets back from a
  # refresh, and a later refresh may go back up to the granted scope, whether
  # by omitting the scope parameter or by asking for the granted scope again.
  describe "narrowing and restoring the scope across refreshes" do
    before do
      default_scopes_exist :public
      optional_scopes_exist :write, :update
      authorization_code_exists application: @client,
                                resource_owner_id: resource_owner.id,
                                resource_owner_type: resource_owner.class.name,
                                scopes: "public write"
    end

    def refresh(token, scope: nil)
      params = refresh_token_endpoint_params(client: @client, refresh_token: token.refresh_token)
      params[:scope] = scope if scope
      post refresh_token_endpoint_url, params: params
      Doorkeeper::AccessToken.last
    end

    it "lets a narrowed chain return to the granted scope" do
      post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)
      granted = Doorkeeper::AccessToken.last
      expect(granted.scopes.to_s).to eq("public write")
      expect(granted.refresh_token_scopes.to_s).to eq("public write")

      narrowed = refresh(granted, scope: "public")
      expect(json_response).to include("scope" => "public", "refresh_token" => narrowed.refresh_token)
      expect(narrowed.scopes.to_s).to eq("public")
      expect(narrowed.refresh_token_scopes.to_s).to eq("public write")

      restored = refresh(narrowed)
      expect(json_response).to include("scope" => "public write", "refresh_token" => restored.refresh_token)
      expect(restored.scopes.to_s).to eq("public write")

      explicit = refresh(restored, scope: "public write")
      expect(json_response).to include("scope" => "public write", "refresh_token" => explicit.refresh_token)
    end

    it "still refuses a scope the resource owner never granted" do
      post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)
      narrowed = refresh(Doorkeeper::AccessToken.last, scope: "public")

      refresh(narrowed, scope: "public write update")

      expect(response).to have_http_status(:bad_request)
      expect(json_response).to include("error" => "invalid_scope")
    end

    context "without the refresh_token_scopes column" do
      before do
        allow(Doorkeeper::AccessToken).to receive(:refresh_token_scopes_supported?).and_return(false)
      end

      it "keeps narrowing the refresh token along with the access token" do
        post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)
        narrowed = refresh(Doorkeeper::AccessToken.last, scope: "public")

        restored = refresh(narrowed)
        expect(json_response).to include("scope" => "public", "refresh_token" => restored.refresh_token)

        refresh(restored, scope: "public write")
        expect(json_response).to include("error" => "invalid_scope")
      end
    end
  end

  # Regression specs for https://github.com/doorkeeper-gem/doorkeeper/issues/1686
  #
  # In `application/x-www-form-urlencoded` payloads (and query strings) a "+"
  # is the encoding of a space, so Rack turns `scope=public+write` into the
  # space-delimited scope list "public write" before Doorkeeper sees it. A
  # literal "+" inside a scope value has to be sent percent-encoded as %2B and
  # names a different, single scope (RFC 6749 §3.3 allows "+" in scope tokens).
  # https://github.com/doorkeeper-gem/doorkeeper/issues/1730
  #
  # The refresh token shares its record with the access token it was issued
  # with, so revoking it used to take the access token down too. With the
  # `refresh_token_revoked_at` column and
  # `revoke_previous_access_token_on_refresh false` only the refresh token is
  # revoked, and the previous access token lives until it expires.
  describe "keeping the previous access token on refresh" do
    before do
      @token = FactoryBot.create(
        :access_token,
        application: @client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    def refresh_with(refresh_token)
      post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
        client: @client, refresh_token: refresh_token,
      )
    end

    def access_protected_resource_with(access_token)
      get "/full_protected_resources", headers: { "HTTP_AUTHORIZATION" => "Bearer #{access_token}" }
    end

    context "when revoke_previous_access_token_on_refresh is disabled" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          use_refresh_token
          revoke_previous_access_token_on_refresh false
        end
      end

      context "when refresh_token revoked on use" do
        it "revokes the previous refresh token and keeps the previous access token usable" do
          refresh_with(@token.refresh_token)
          new_token = Doorkeeper::AccessToken.last

          access_protected_resource_with(new_token.token)
          expect(response).to be_successful

          @token.reload
          expect(@token).to be_refresh_token_revoked
          expect(@token).not_to be_revoked

          access_protected_resource_with(@token.token)
          expect(response).to be_successful

          refresh_with(@token.refresh_token)
          expect(response).to have_http_status(:bad_request)
          expect(json_response).to include("error" => "invalid_grant")

          refresh_with(new_token.refresh_token)
          expect(response).to be_successful
        end

        # The grace period of #1787 is untouched: nothing is revoked until the
        # rotated access token is first used.
        it "accepts the same refresh token again while the rotated access token is unused" do
          refresh_with(@token.refresh_token)
          refresh_with(@token.refresh_token)

          expect(response).to be_successful
          expect(@token.reload).not_to be_refresh_token_revoked
        end

        it "lets the previous access token expire on its own" do
          refresh_with(@token.refresh_token)
          access_protected_resource_with(Doorkeeper::AccessToken.last.token)

          @token.update_attribute :expires_in, -100

          access_protected_resource_with(@token.token)
          expect(response).to have_http_status(:unauthorized)
        end
      end

      context "when refresh_token revoked on refresh_token request" do
        before do
          allow(Doorkeeper::AccessToken).to receive(:refresh_token_revoked_on_use?).and_return(false)
        end

        it "revokes the previous refresh token and keeps the previous access token usable" do
          refresh_with(@token.refresh_token)
          expect(response).to be_successful

          @token.reload
          expect(@token).to be_refresh_token_revoked
          expect(@token).not_to be_revoked

          access_protected_resource_with(@token.token)
          expect(response).to be_successful

          refresh_with(@token.refresh_token)
          expect(response).to have_http_status(:bad_request)
          expect(json_response).to include("error" => "invalid_grant")
        end
      end

      context "without the refresh_token_revoked_at column" do
        before do
          allow(Doorkeeper::AccessToken).to receive(:refresh_token_revoked_at_supported?).and_return(false)
        end

        it "revokes the previous access token together with its refresh token" do
          refresh_with(@token.refresh_token)
          access_protected_resource_with(Doorkeeper::AccessToken.last.token)

          expect(@token.reload).to be_revoked
          expect(@token[:refresh_token_revoked_at]).to be_nil

          access_protected_resource_with(@token.token)
          expect(response).to have_http_status(:unauthorized)
        end
      end

      context "with reuse_access_token" do
        before do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            use_refresh_token
            reuse_access_token
            revoke_previous_access_token_on_refresh false
          end
        end

        # The previous record still carries a usable access token, so it is
        # among the candidates for reuse, but its refresh token is dead.
        it "does not hand out the previous record with its revoked refresh token" do
          refresh_with(@token.refresh_token)
          new_token = Doorkeeper::AccessToken.last
          access_protected_resource_with(new_token.token)
          new_token.revoke

          expect(@token.reload).to be_accessible
          expect(@token).to be_refresh_token_revoked

          authorization_code_exists application: @client,
                                    resource_owner_id: resource_owner.id,
                                    resource_owner_type: resource_owner.class.name,
                                    scopes: @token.scopes.to_s
          post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)

          expect(response).to be_successful
          expect(json_response["access_token"]).not_to eq(@token.token)
          expect(json_response["refresh_token"]).to be_present
          expect(json_response["refresh_token"]).not_to eq(@token.refresh_token)

          refresh_with(json_response["refresh_token"])
          expect(response).to be_successful
        end
      end
    end

    context "when revoke_previous_access_token_on_refresh is left enabled (default)" do
      it "revokes the previous access token once the rotated one is used" do
        refresh_with(@token.refresh_token)
        access_protected_resource_with(Doorkeeper::AccessToken.last.token)

        expect(@token.reload).to be_revoked
        expect(@token.refresh_token_revoked_at).to be_nil

        access_protected_resource_with(@token.token)
        expect(response).to have_http_status(:unauthorized)
      end

      it "revokes the previous access token immediately without the previous_refresh_token column" do
        allow(Doorkeeper::AccessToken).to receive(:refresh_token_revoked_on_use?).and_return(false)

        refresh_with(@token.refresh_token)

        expect(@token.reload).to be_revoked
        expect(@token.refresh_token_revoked_at).to be_nil

        access_protected_resource_with(@token.token)
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe "scope syntax when refreshing a token" do
    before do
      @token = FactoryBot.create(
        :access_token,
        application: @client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
        scopes: "public write",
      )
    end

    ["public  write", " public", "public ", " "].each do |scope|
      it "rejects #{scope.inspect} without issuing a token" do
        params = refresh_token_endpoint_params(client: @client, refresh_token: @token.refresh_token)
        expect do
          post refresh_token_endpoint_url, params: params.merge(scope: scope)
        end.not_to change(Doorkeeper::AccessToken, :count)

        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include("error" => "invalid_scope")
      end
    end

    it "keeps the granted scopes for an empty scope parameter" do
      post refresh_token_endpoint_url, params: raw_form_refresh_params(scope: "")

      expect(response).to have_http_status(:ok)
      expect(json_response["scope"]).to eq("public write")
    end

    it "treats '+' between scopes as an encoded space" do
      post refresh_token_endpoint_url,
           params: raw_form_refresh_params(scope: "public+write"),
           headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }

      new_token = Doorkeeper::AccessToken.last
      expect(json_response).to include(
        "access_token" => new_token.token,
        "scope" => "public write",
      )
    end

    it "treats a percent-encoded '+' as part of a single scope name and rejects it when unknown" do
      post refresh_token_endpoint_url,
           params: raw_form_refresh_params(scope: "public%2Bwrite"),
           headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }

      expect(json_response).to include("error" => "invalid_scope")
    end

    def raw_form_refresh_params(scope:)
      "grant_type=refresh_token" \
        "&client_id=#{CGI.escape(@client.uid)}" \
        "&client_secret=#{CGI.escape(@client.secret)}" \
        "&refresh_token=#{CGI.escape(@token.refresh_token)}" \
        "&scope=#{scope}"
    end
  end

  context "when refreshing the token with multiple sessions (devices)" do
    before do
      # enable password auth to simulate other devices
      config_is_set(:grant_flows, ["password"])
      config_is_set(:resource_owner_from_credentials) do
        User.authenticate! params[:username], params[:password]
      end
      create_resource_owner
      _another_token = post token_endpoint_url, params: password_token_endpoint_params(
        client: @client, resource_owner: resource_owner,
      )
      last_token.update(created_at: 5.seconds.ago)

      @token = FactoryBot.create(
        :access_token,
        application: @client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
      @token.update_attribute :expires_in, -100
    end

    context "when refresh_token revoked on use" do
      it "client request a token after creating another token with the same user" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include("refresh_token" => last_token.refresh_token)
        expect(@token.reload).not_to be_revoked
      end
    end

    context "when refresh_token revoked on refresh_token request" do
      before do
        allow(Doorkeeper::AccessToken).to receive(:refresh_token_revoked_on_use?).and_return(false)
      end

      it "client request a token after creating another token with the same user" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include("refresh_token" => last_token.refresh_token)
        expect(@token.reload).to be_revoked
      end
    end

    context "when custom_access_token_expires_in is configured" do
      before do
        @token.update_attribute :expires_in, 3600
      end

      # https://github.com/doorkeeper-gem/doorkeeper/issues/1364: the TTL a
      # grant type was given must not be replaced by access_token_expires_in
      # on refresh when the callable does not decide for refresh_token.
      it "keeps the expiry of the refreshed token when the callable returns nil" do
        config_is_set(:custom_access_token_expires_in) do |context|
          1.hour if context.grant_type == Doorkeeper::OAuth::PASSWORD
        end

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include("expires_in" => 3600)
        expect(Doorkeeper::AccessToken.last.expires_in).to eq(3600)
      end

      it "uses the expiry the callable returns for the refresh_token grant" do
        config_is_set(:custom_access_token_expires_in) do |context|
          10.minutes if context.grant_type == Doorkeeper::OAuth::REFRESH_TOKEN
        end

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include("expires_in" => 600)
        expect(Doorkeeper::AccessToken.last.expires_in).to eq(600)
      end
    end

    context "when public_client_access_token_expires_in is configured" do
      before do
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        @token.update_attribute :expires_in, nil
      end

      it "caps the expiry of the token refreshed by a public client" do
        @client.update_attribute :confidential, false

        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client_id: @client.uid, refresh_token: @token.refresh_token,
        )

        expect(json_response).to include("expires_in" => 600)
        expect(Doorkeeper::AccessToken.last.expires_in).to eq(600)
      end

      it "keeps the expiry of the token refreshed by a confidential client" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        expect(json_response).not_to have_key("expires_in")
        expect(Doorkeeper::AccessToken.last.expires_in).to be_nil
      end
    end

    context "when custom_access_token_attributes are configured" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          custom_access_token_attributes [:tenant_name]
        end

        @token = FactoryBot.create(
          :access_token,
          application: @client,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
          tenant_name: "Tenant 1",
        )
      end

      it "copies custom attributes from the previous token into the new token" do
        post refresh_token_endpoint_url, params: refresh_token_endpoint_params(
          client: @client, refresh_token: @token.refresh_token,
        )

        new_token = Doorkeeper::AccessToken.last
        expect(new_token.tenant_name).to eq("Tenant 1")
      end
    end

    def last_token
      Doorkeeper::AccessToken.last_authorized_token_for(
        @client.id, resource_owner,
      )
    end
  end

  context "when using dpop" do
    def build_dpop_proof(htm: "POST", htu: "http://www.example.com/oauth/token", signing_key: self.signing_key)
      super
    end

    let(:invalid_dpop_proof) { build_dpop_proof(htm: "X") }
    let(:mismatched_dpop_proof) { build_dpop_proof(signing_key: OpenSSL::PKey::EC.generate("prime256v1")) }
    let(:valid_dpop_proof) { build_dpop_proof }

    let(:jkt) { JWT::JWK::Thumbprint.new(JWT::JWK.new(signing_key)).generate }
    let(:signing_key) { OpenSSL::PKey::EC.generate("prime256v1") }

    let!(:token) do
      FactoryBot.create(
        :access_token,
        application: client,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        use_refresh_token: true,
      )
    end

    context "with a private client" do
      def make_refresh_request(headers: {})
        post refresh_token_endpoint_url,
             params: refresh_token_endpoint_params(client:, refresh_token: token.refresh_token),
             headers:
      end

      let(:client) { @client }

      it "binds the new access token to the dpop proof's public key if it is valid" do
        make_refresh_request(headers: { "HTTP_DPOP" => valid_dpop_proof })

        new_token = Doorkeeper::AccessToken.last
        expect(json_response).to include(
          "access_token" => new_token.token,
          "token_type" => "DPoP",
          "refresh_token" => new_token.refresh_token,
        )
        expect(new_token).to be_uses_dpop
        expect(new_token.dpop_jkt).to eq(jkt)
      end

      it "does not issue a new access token if dpop proof is invalid" do
        expect do
          make_refresh_request(headers: { "HTTP_DPOP" => invalid_dpop_proof })
        end.not_to change(Doorkeeper::AccessToken, :count)

        expect(json_response).to match(
          "error" => "invalid_dpop_proof",
          "error_description" => "Invalid DPoP proof",
        )
      end

      it "reports invalid_client, not invalid_dpop_proof, when both the secret and dpop proof are invalid" do
        expect do
          post refresh_token_endpoint_url,
               params: refresh_token_endpoint_params(client:, client_secret: "wrong-secret", refresh_token: token.refresh_token),
               headers: { "HTTP_DPOP" => invalid_dpop_proof }
        end.not_to change(Doorkeeper::AccessToken, :count)

        expect(response.status).to eq(401)
        expect(json_response).to include("error" => "invalid_client")
      end

      context "when refreshing an access token that uses dpop" do
        let!(:token) { super().tap { |it| it.update!(dpop_jkt: jkt) } }

        it "issues a new access token without presenting a dpop proof since it already presents client credentials to refresh" do
          make_refresh_request

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "DPoP",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).to be_uses_dpop
          expect(new_token.dpop_jkt).to eq(token.dpop_jkt)
        end

        it "does not issue a new access token if dpop proof is invalid" do
          expect do
            make_refresh_request(headers: { "HTTP_DPOP" => invalid_dpop_proof })
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end

        it "does not issue a new access token with the old binding if dpop proof is empty" do
          expect do
            make_refresh_request(headers: { "HTTP_DPOP" => "" })
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end

        it "binds the new access token to the dpop proof's new public key so long as it is valid" do
          make_refresh_request(headers: { "HTTP_DPOP" => mismatched_dpop_proof })

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "DPoP",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).to be_uses_dpop
          expect(new_token.dpop_jkt).not_to eq(token.dpop_jkt)

          jkt_from_mismatched_dpop_proof =
            JWT::JWK::Thumbprint.new(JWT::JWK.import(JWT.decode(mismatched_dpop_proof, nil, false)[1]["jwk"])).generate
          expect(new_token.dpop_jkt).to eq(jkt_from_mismatched_dpop_proof)
        end
      end

      context "when dpop is not supported" do
        before { allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false) }

        it "does not build a dpop proof, so the optional jwt gem is never required" do
          expect(Doorkeeper::OAuth::DPoPProof).not_to receive(:new)

          expect do
            make_refresh_request
          end.to change(Doorkeeper::AccessToken, :count).by(1)
        end

        it "issues a new unbound access token if the dpop proof is valid" do
          make_refresh_request(headers: { "HTTP_DPOP" => valid_dpop_proof })

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "Bearer",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).not_to be_uses_dpop
        end

        it "issues a new unbound access token if the dpop proof is invalid" do
          make_refresh_request(headers: { "HTTP_DPOP" => invalid_dpop_proof })

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "Bearer",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).not_to be_uses_dpop
        end
      end

      context "when dpop is required" do
        before { config_is_set(:force_dpop, true) }

        it "does not issue a new access token if the dpop proof is missing" do
          expect do
            make_refresh_request
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end

        context "when refreshing an access token that uses dpop" do
          let!(:token) { super().tap { |it| it.update!(dpop_jkt: jkt) } }

          it "issues a new access token without presenting a dpop proof since it already presents client credentials to refresh" do
            make_refresh_request

            new_token = Doorkeeper::AccessToken.last
            expect(json_response).to include(
              "access_token" => new_token.token,
              "token_type" => "DPoP",
              "refresh_token" => new_token.refresh_token,
            )
            expect(new_token).to be_uses_dpop
            expect(new_token.dpop_jkt).to eq(token.dpop_jkt)
          end

          it "binds the new access token to the dpop proof's new public key so long as it is valid" do
            make_refresh_request(headers: { "HTTP_DPOP" => mismatched_dpop_proof })

            new_token = Doorkeeper::AccessToken.last
            expect(json_response).to include(
              "access_token" => new_token.token,
              "token_type" => "DPoP",
              "refresh_token" => new_token.refresh_token,
            )
            expect(new_token).to be_uses_dpop
            expect(new_token.dpop_jkt).not_to eq(token.dpop_jkt)

            jkt_from_mismatched_dpop_proof =
              JWT::JWK::Thumbprint.new(JWT::JWK.import(JWT.decode(mismatched_dpop_proof, nil, false)[1]["jwk"])).generate
            expect(new_token.dpop_jkt).to eq(jkt_from_mismatched_dpop_proof)
          end
        end
      end
    end

    context "with a public client" do
      def make_refresh_request(headers: {})
        post refresh_token_endpoint_url,
             params: refresh_token_endpoint_params(client_id: client.uid, refresh_token: token.refresh_token),
             headers:
      end

      let(:client) { FactoryBot.create(:application, confidential: false) }

      it "binds the new access token to the dpop proof's public key if it is valid" do
        make_refresh_request(headers: { "HTTP_DPOP" => valid_dpop_proof })

        new_token = Doorkeeper::AccessToken.last
        expect(json_response).to include(
          "access_token" => new_token.token,
          "token_type" => "DPoP",
          "refresh_token" => new_token.refresh_token,
        )
        expect(new_token).to be_uses_dpop
        expect(new_token.dpop_jkt).to eq(jkt)
      end

      it "does not issue a new access token if dpop proof is invalid" do
        expect do
          make_refresh_request(headers: { "HTTP_DPOP" => invalid_dpop_proof })
        end.not_to change(Doorkeeper::AccessToken, :count)

        expect(json_response).to match(
          "error" => "invalid_dpop_proof",
          "error_description" => "Invalid DPoP proof",
        )
      end

      context "when refreshing an access token that uses dpop" do
        let!(:token) { super().tap { |it| it.update!(dpop_jkt: jkt) } }

        it "does not issue a new access token if dpop proof is missing" do
          expect do
            make_refresh_request
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end

        it "does not issue a new access token if the public keys are mismatched" do
          expect do
            make_refresh_request(headers: { "HTTP_DPOP" => mismatched_dpop_proof })
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end
      end

      context "when dpop is not supported" do
        before { allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false) }

        it "does not build a dpop proof, so the optional jwt gem is never required" do
          expect(Doorkeeper::OAuth::DPoPProof).not_to receive(:new)

          expect do
            make_refresh_request
          end.to change(Doorkeeper::AccessToken, :count).by(1)
        end

        it "issues a new unbound access token if the dpop proof is valid" do
          make_refresh_request(headers: { "HTTP_DPOP" => valid_dpop_proof })

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "Bearer",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).not_to be_uses_dpop
        end

        it "issues a new unbound access token if the dpop proof is invalid" do
          make_refresh_request(headers: { "HTTP_DPOP" => invalid_dpop_proof })

          new_token = Doorkeeper::AccessToken.last
          expect(json_response).to include(
            "access_token" => new_token.token,
            "token_type" => "Bearer",
            "refresh_token" => new_token.refresh_token,
          )
          expect(new_token).not_to be_uses_dpop
        end
      end

      context "when dpop is required" do
        before { config_is_set(:force_dpop, true) }

        it "does not issue a new access token if the dpop proof is missing" do
          expect do
            make_refresh_request
          end.not_to change(Doorkeeper::AccessToken, :count)

          expect(json_response).to match(
            "error" => "invalid_dpop_proof",
            "error_description" => "Invalid DPoP proof",
          )
        end

        context "when refreshing an access token that uses dpop" do
          let!(:token) { super().tap { |it| it.update!(dpop_jkt: jkt) } }

          it "does not issue a new access token if the dpop proof is missing" do
            expect do
              make_refresh_request
            end.not_to change(Doorkeeper::AccessToken, :count)

            expect(json_response).to match(
              "error" => "invalid_dpop_proof",
              "error_description" => "Invalid DPoP proof",
            )
          end
        end
      end
    end
  end
end
