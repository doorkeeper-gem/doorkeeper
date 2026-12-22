# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Authorization endpoint with no resource owner", type: :request do
  let(:redirect_uri) { "https://app.example.com/callback" }
  let(:application) do
    FactoryBot.create(:application, confidential: true, redirect_uri: redirect_uri, scopes: "public admin")
  end
  let(:params) do
    { client_id: application.uid, redirect_uri: redirect_uri, response_type: response_type, scope: "admin" }
  end
  let(:response_type) { "token" }

  before do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      grant_flows %w[authorization_code implicit client_credentials]
      default_scopes :public
      optional_scopes :admin
    end
  end

  # A block written as a bare lookup: it answers nil and halts nothing.
  context "when the resource owner authenticator answers nil" do
    before do
      config_is_set(:authenticate_resource_owner) { nil }
    end

    it "refuses to issue an implicit access token" do
      expect { post "/oauth/authorize", params: params }
        .not_to(change { Doorkeeper::AccessToken.count })

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Location"]).to be_nil
    end

    it "refuses to issue an authorization code" do
      expect { post "/oauth/authorize", params: params.merge(response_type: "code") }
        .not_to(change { Doorkeeper::AccessGrant.count })

      expect(response).to have_http_status(:unauthorized)
    end

    it "still renders the authorization form, which issues nothing" do
      expect { get "/oauth/authorize", params: params }
        .not_to(change { Doorkeeper::AccessToken.count })

      expect(response).to have_http_status(:ok)
    end

    # A token with no resource owner is what the client credentials flow
    # issues. It is the record a nil owner matches when consent is skipped.
    context "with a client credentials token and reuse_access_token" do
      let!(:client_token) do
        FactoryBot.create(:access_token, application: application, resource_owner_id: nil, scopes: "admin")
      end

      before do
        config_is_set(:reuse_access_token, true)
      end

      it "does not skip consent and hand the token out" do
        get "/oauth/authorize", params: params

        expect(response).to have_http_status(:ok)
        expect(response.headers["Location"]).to be_nil
        expect(response.body).not_to include(client_token.token)
      end

      it "refuses the form submission too" do
        expect { post "/oauth/authorize", params: params }
          .not_to(change { Doorkeeper::AccessToken.count })

        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "does not skip consent when skip_authorization answers true" do
      config_is_set(:skip_authorization) { true }

      expect { get "/oauth/authorize", params: params }
        .not_to(change { Doorkeeper::AccessToken.count })

      expect(response).to have_http_status(:ok)
      expect(response.headers["Location"]).to be_nil
    end

    it "still lets the request be denied" do
      delete "/oauth/authorize", params: params

      expect(response).to have_http_status(:found)
      expect(response.headers["Location"]).to include("error=access_denied")
    end
  end

  # The suite resets the configuration before every example, so no block is
  # configured here and Doorkeeper's own default one runs: it warns that the
  # authenticator is not configured and answers nil.
  context "with the default resource owner authenticator" do
    it "refuses to issue an implicit access token" do
      expect(Rails.logger).to receive(:warn).at_least(:once)

      expect { post "/oauth/authorize", params: params }
        .not_to(change { Doorkeeper::AccessToken.count })

      expect(response).to have_http_status(:unauthorized)
    end
  end

  # Truthy answers that store no owner. Each one would be written to the
  # grant or the token as a NULL resource owner, exactly as nil is.
  {
    "a record that was never saved" => proc { User.new },
    "a null object whose id is nil" => proc { Struct.new(:id).new(nil) },
    "an empty string" => proc { "" },
  }.each do |description, answer|
    context "when the resource owner authenticator answers #{description}" do
      before do
        config_is_set(:authenticate_resource_owner, &answer)
      end

      it "refuses to issue an implicit access token" do
        expect { post "/oauth/authorize", params: params }
          .not_to(change { Doorkeeper::AccessToken.count })

        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Location"]).to be_nil
      end

      it "refuses to issue an authorization code" do
        expect { post "/oauth/authorize", params: params.merge(response_type: "code") }
          .not_to(change { Doorkeeper::AccessGrant.count })

        expect(response).to have_http_status(:unauthorized)
      end

      it "does not skip consent and hand out a client credentials token" do
        client_token = FactoryBot.create(
          :access_token, application: application, resource_owner_id: nil, scopes: "admin",
        )
        config_is_set(:reuse_access_token, true)

        get "/oauth/authorize", params: params

        expect(response).to have_http_status(:ok)
        expect(response.headers["Location"]).to be_nil
        expect(response.body).not_to include(client_token.token)
      end

      it "does not skip consent when skip_authorization answers true" do
        config_is_set(:skip_authorization) { true }

        expect { get "/oauth/authorize", params: params }
          .not_to(change { Doorkeeper::AccessToken.count })

        expect(response).to have_http_status(:ok)
        expect(response.headers["Location"]).to be_nil
      end
    end
  end

  context "when a resource owner is signed in" do
    let!(:resource_owner) { FactoryBot.create(:resource_owner) }

    before do
      config_is_set(:authenticate_resource_owner) { User.first }
    end

    it "issues the implicit access token to that resource owner" do
      expect { post "/oauth/authorize", params: params }
        .to change { Doorkeeper::AccessToken.count }.by(1)

      expect(response).to have_http_status(:found)
      expect(response.headers["Location"]).to include("access_token=")
      expect(Doorkeeper::AccessToken.last.resource_owner_id).to eq(resource_owner.id)
    end
  end

  # `resource_owner_authenticator` may answer the owner's id rather than a
  # record; that id is what gets stored.
  context "when the resource owner authenticator answers a bare id" do
    let!(:resource_owner) { FactoryBot.create(:resource_owner) }

    before do
      config_is_set(:authenticate_resource_owner) { User.first.id }
    end

    it "issues the implicit access token to that resource owner" do
      expect { post "/oauth/authorize", params: params }
        .to change { Doorkeeper::AccessToken.count }.by(1)

      expect(response).to have_http_status(:found)
      expect(Doorkeeper::AccessToken.last.resource_owner_id).to eq(resource_owner.id)
    end
  end

  # An object of the host application's own, with an id and no `to_key`. It
  # is somebody, so it is granted, and the token has to be stored as theirs:
  # stored with no owner, it would be the token the guard above refuses.
  context "when the resource owner authenticator answers an object with an id that is not a record" do
    let!(:resource_owner) { FactoryBot.create(:resource_owner) }

    before do
      config_is_set(:authenticate_resource_owner) { Struct.new(:id).new(User.first.id) }
    end

    it "issues the implicit access token to that resource owner" do
      expect { post "/oauth/authorize", params: params }
        .to change { Doorkeeper::AccessToken.count }.by(1)

      expect(response).to have_http_status(:found)
      expect(Doorkeeper::AccessToken.last.resource_owner_id).to eq(resource_owner.id)
    end

    it "issues the authorization code to that resource owner" do
      expect { post "/oauth/authorize", params: params.merge(response_type: "code") }
        .to change { Doorkeeper::AccessGrant.count }.by(1)

      expect(Doorkeeper::AccessGrant.last.resource_owner_id).to eq(resource_owner.id)
    end
  end
end
