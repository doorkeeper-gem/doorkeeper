# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::AuthorizationsController, type: :controller do
  include AuthorizationRequestHelper

  render_views

  class ActionDispatch::TestResponse
    def query_params
      @query_params ||= begin
        fragment = URI.parse(location).fragment
        Rack::Utils.parse_query(fragment)
      end
    end
  end

  let(:client) { FactoryBot.create :application }
  let(:user) { User.create!(name: "Joe", password: "sekret") }

  let(:access_token) do
    FactoryBot.build :access_token,
                     resource_owner_id: user.id,
                     resource_owner_type: user.class.name,
                     application_id: client.id,
                     scopes: "default"
  end

  let(:response_json_body) { JSON.parse(response.body) }

  before do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      default_scopes :default

      custom_access_token_expires_in(lambda do |context|
        context.grant_type == Doorkeeper::OAuth::IMPLICIT ? 1234 : nil
      end)
    end

    allow(Doorkeeper.config).to receive_messages(grant_flows: ["implicit"], authenticate_resource_owner: ->(_) { authenticator_method })
    allow(subject).to receive(:authenticator_method).and_return(user)
  end

  describe "POST #create" do
    context "without response_mode parameter" do
      before do
        post :create, params: { client_id: client.uid, response_type: "token", redirect_uri: client.redirect_uri }
      end

      it "redirects after authorization" do
        expect(response).to be_redirect
        expect(subject).to receive(:authenticator_method).at_most(:once)
      end

      it "redirects to client redirect uri" do
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "includes access token in fragment" do
        expect(response.query_params["access_token"]).to eq(Doorkeeper::AccessToken.first.token)
      end

      it "includes token type in fragment" do
        expect(response.query_params["token_type"]).to eq("Bearer")
      end

      it "includes token expiration in fragment" do
        expect(response.query_params["expires_in"].to_i).to eq(1234)
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end

    context "with 'form_post' as response_mode" do
      before do
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders 200 status" do
        expect(response.status).to eq 200
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to eq(1)
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end
  end

  describe "POST #create in API mode" do
    context "without response_mode parameter" do
      before do
        allow(Doorkeeper.config).to receive(:api_only).and_return(true)
        post :create, params: { client_id: client.uid, response_type: "token", redirect_uri: client.redirect_uri }
      end

      let(:redirect_uri) { response_json_body["redirect_uri"] }

      it "renders success after authorization" do
        expect(response).to be_successful
      end

      it "renders correct redirect uri" do
        expect(redirect_uri).to match(/^#{client.redirect_uri}/)
      end

      it "includes access token in fragment" do
        expect(redirect_uri.match(/access_token=([a-zA-Z0-9\-_]+)&?/)[1]).to eq(Doorkeeper::AccessToken.first.token)
      end

      it "includes token type in fragment" do
        expect(redirect_uri.match(/token_type=(\w+)&?/)[1]).to eq "Bearer"
      end

      it "includes token expiration in fragment" do
        expect(redirect_uri.match(/expires_in=(\d+)&?/)[1].to_i).to eq 1234
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end

    context "with 'form_post' as response_mode" do
      before do
        allow(Doorkeeper.config).to receive(:api_only).and_return(true)
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders success after authorization" do
        expect(response).to be_successful
      end

      it "renders correct status" do
        expect(response_json_body["status"]).to eq "post"
      end

      it "renders correct redirect uri" do
        expect(response_json_body["redirect_uri"]).to eq(client.redirect_uri)
      end

      it "includes access token in fragment" do
        expect(response_json_body["body"]["access_token"]).to eq(Doorkeeper::AccessToken.first.token)
      end

      it "includes token type in fragment" do
        expect(response_json_body["body"]["token_type"]).to eq "Bearer"
      end

      it "includes token expiration in fragment" do
        expect(response_json_body["body"]["expires_in"]).to eq 1234
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end
  end

  describe "POST #create with errors" do
    context "when missing client_id" do
      before do
        post :create, params: {
          client_id: "",
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders 400 error" do
        expect(response.status).to eq 400
      end

      it "includes error name" do
        expect(response_json_body["error"]).to eq("invalid_request")
      end

      it "includes error description" do
        expect(response_json_body["error_description"]).to eq(
          translated_invalid_request_error_message(:missing_param, :client_id),
        )
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when client can not use grant flow" do
      before do
        config_is_set(:allow_grant_flow_for_client, ->(*_) { false })
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "redirects with error" do
        expect(response).to be_redirect
      end

      it "includes error name" do
        expect(response.query_params["error"]).to eq("unauthorized_client")
      end

      it "includes error description" do
        expect(response.query_params["error_description"]).to eq(
          translated_error_message(:unauthorized_client),
        )
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when user cannot access application" do
      before do
        allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false })
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "redirects with error" do
        expect(response).to be_redirect
      end

      it "includes error name" do
        expect(response.query_params["error"]).to eq("access_denied")
      end

      it "includes error description" do
        expect(response.query_params["error_description"]).to eq(
          translated_error_message(:access_denied),
        )
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when other error happens" do
      before do
        default_scopes_exist :public

        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
        }
      end

      it "redirects after authorization" do
        expect(response).to be_redirect
      end

      it "redirects to client redirect uri" do
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "does not include access token in fragment" do
        expect(response.query_params["access_token"]).to be_nil
      end

      it "includes error in fragment" do
        expect(response.query_params["error"]).to eq("invalid_scope")
      end

      it "includes error description in fragment" do
        expect(response.query_params["error_description"]).to eq(translated_error_message(:invalid_scope))
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "with 'form_post' as response_mode" do
      before do
        default_scopes_exist :public

        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "redirects after authorization" do
        expect(response.status).to eq 200
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end

      it "includes the error in the redirect post" do
        expect(response.body).to include("invalid_scope")
      end
    end
  end

  describe "POST #create in API mode with errors" do
    before { config_is_set(:api_only, true) }

    # RFC 9207 requires iss only on responses returned to the client. A
    # non-redirectable error is rendered to the user rather than redirected to
    # the client, so it must not carry iss even when an issuer is configured.
    context "when an issuer is configured and the error is non-redirectable" do
      before do
        config_is_set(:issuer, "https://auth.example.com")
        post :create, params: {
          client_id: "",
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "omits the iss parameter from the rendered error" do
        expect(response_json_body).not_to have_key("iss")
      end
    end

    context "when missing client_id" do
      before do
        post :create, params: {
          client_id: "",
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders 400 error" do
        expect(response.status).to eq 400
      end

      it "includes error name" do
        expect(response_json_body["error"]).to eq("invalid_request")
      end

      it "includes error description" do
        expect(response_json_body["error_description"]).to eq(
          translated_invalid_request_error_message(:missing_param, :client_id),
        )
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when client can not use grant flow" do
      before do
        config_is_set(:allow_grant_flow_for_client, ->(*_) { false })
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders 400 response with redirect info" do
        expect(response.status).to eq 400
      end

      it "includes redirect status" do
        expect(response_json_body["status"]).to eq("redirect")
      end

      it "includes redirect_uri with error info" do
        expect(response_json_body["redirect_uri"]).to include("error=unauthorized_client")
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when user cannot access application" do
      before do
        allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false })

        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders 400 response with redirect info" do
        expect(response.status).to eq 400
      end

      it "includes redirect status" do
        expect(response_json_body["status"]).to eq("redirect")
      end

      it "includes redirect_uri with error info" do
        expect(response_json_body["redirect_uri"]).to include("error=access_denied")
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "when other error happens" do
      before do
        default_scopes_exist :public

        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
        }
      end

      let(:redirect_uri) { response_json_body["redirect_uri"] }

      it "renders 400 error" do
        expect(response.status).to eq 400
      end

      it "includes correct redirect URI" do
        expect(redirect_uri).to match(/^#{client.redirect_uri}/)
      end

      it "does not include access token in fragment" do
        expect(redirect_uri.match(/access_token=([a-f0-9]+)&?/)).to be_nil
      end

      it "includes error in redirect uri" do
        expect(redirect_uri.match(/error=([a-z_]+)&?/)[1]).to eq "invalid_scope"
      end

      it "includes error description in redirect uri" do
        expect(redirect_uri.match(/error_description=(.+)&?/)[1]).not_to be_nil
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    context "with 'form_post' as response_mode" do
      before do
        default_scopes_exist :public

        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders 400 error" do
        expect(response.status).to eq 400
      end

      it "renders correct status" do
        expect(response_json_body["status"]).to eq "post"
      end

      it "renders correct redirect uri" do
        expect(response_json_body["redirect_uri"]).to eq(client.redirect_uri)
      end

      it "includes access token in fragment" do
        expect(response_json_body["body"]["access_token"]).to be_nil
      end

      it "includes token type in fragment" do
        expect(response_json_body["body"]["error"]).to eq "invalid_scope"
      end

      it "includes token expiration in fragment" do
        expect(response_json_body["body"]["error_description"]).not_to be_nil
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end

    # RFC 9207: a redirectable authorization error returned to the client must
    # carry iss regardless of the response mode the client requested.
    context "when an issuer is configured for a redirectable error" do
      before { config_is_set(:issuer, "https://auth.example.com") }

      context "with a query/fragment redirect" do
        before do
          default_scopes_exist :public
          post :create, params: {
            client_id: client.uid,
            response_type: "token",
            scope: "invalid",
            redirect_uri: client.redirect_uri,
          }
        end

        it "includes iss in the redirect uri" do
          expect(response_json_body["redirect_uri"]).to include("iss=https%3A%2F%2Fauth.example.com")
        end
      end

      context "with a form_post response" do
        before do
          default_scopes_exist :public
          post :create, params: {
            client_id: client.uid,
            response_type: "token",
            scope: "invalid",
            redirect_uri: client.redirect_uri,
            response_mode: "form_post",
          }
        end

        it "includes iss in the form_post body" do
          expect(response_json_body["body"]["iss"]).to eq("https://auth.example.com")
        end
      end
    end
  end

  describe "POST #create with application already authorized" do
    before do
      allow(Doorkeeper.config).to receive(:reuse_access_token).and_return(true)

      access_token.save!

      post :create, params: {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
      }
    end

    it "returns the existing access token in a fragment" do
      expect(response.query_params["access_token"]).to eq(access_token.token)
    end

    it "does not creates a new access token" do
      expect(Doorkeeper::AccessToken.count).to eq(1)
    end
  end

  # Regression coverage for #1576, which reported `strategy.pre_auth` and
  # `strategy.request.pre_auth` disagreeing on the requested scopes. The
  # controller memoizes a single PreAuthorization that the strategy and its
  # request both read, so the two references cannot diverge.
  describe "POST #create with a non-default scope requested (#1576)" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_scopes :read
        optional_scopes :write
        enforce_configured_scopes
      end

      allow(Doorkeeper.config).to receive_messages(
        grant_flows: ["authorization_code"],
        authenticate_resource_owner: ->(_) { authenticator_method },
      )
      allow(subject).to receive(:authenticator_method).and_return(user)

      post :create, params: {
        client_id: client.uid,
        response_type: "code",
        redirect_uri: client.redirect_uri,
        scope: "write",
      }
    end

    it "shares one pre_auth between the controller, the strategy and its request" do
      strategy = subject.send(:strategy)

      expect(strategy.pre_auth.scopes.to_s).to eq(strategy.request.pre_auth.scopes.to_s)
      expect(strategy.pre_auth.scopes.to_s).to eq(subject.send(:pre_auth).scopes.to_s)
    end

    it "keeps the requested scope on the pre_auth and the issued grant" do
      strategy = subject.send(:strategy)

      expect(strategy.request.pre_auth.scopes.to_s).to eq("write")
      expect(Doorkeeper::AccessGrant.last.scopes.to_s).to eq("write")
    end
  end

  describe "POST #create with callbacks" do
    after do
      client.update_attribute :redirect_uri, "urn:ietf:wg:oauth:2.0:oob"
    end

    describe "when successful" do
      after do
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "calls :before_successful_authorization callback" do
        expect(Doorkeeper.config)
          .to receive_message_chain(:before_successful_authorization, :call)
          .with(instance_of(described_class), instance_of(Doorkeeper::OAuth::Hooks::Context))
      end

      it "calls :after_successful_authorization callback" do
        expect(Doorkeeper.config)
          .to receive_message_chain(:after_successful_authorization, :call)
          .with(instance_of(described_class), instance_of(Doorkeeper::OAuth::Hooks::Context))
      end
    end

    describe "with errors" do
      after do
        post :create, params: { client_id: client.uid, response_type: "token", redirect_uri: "bad_uri" }
      end

      it "does not call :before_successful_authorization callback" do
        expect(Doorkeeper.config).not_to receive(:before_successful_authorization)
      end

      it "does not call :after_successful_authorization callback" do
        expect(Doorkeeper.config).not_to receive(:after_successful_authorization)
      end
    end
  end

  describe "GET #new token request with native url and skip_authorization true" do
    include_context "with oob redirect uris allowed"

    before do
      allow(Doorkeeper.config).to receive(:skip_authorization).and_return(proc do
        true
      end)

      client.update_attribute :redirect_uri, "urn:ietf:wg:oauth:2.0:oob"

      get :new, params: {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
      }
    end

    it "redirects immediately" do
      expect(response).to be_redirect
      expect(response.location).to match(%r{/oauth/token/info\?access_token=})
    end

    it "does not issue a grant" do
      expect(Doorkeeper::AccessGrant.count).to be 0
    end

    it "issues a token" do
      expect(Doorkeeper::AccessToken.count).to be 1
    end
  end

  describe "GET #new code request with native url and skip_authorization true" do
    include_context "with oob redirect uris allowed"

    before do
      allow(Doorkeeper.config).to receive_messages(grant_flows: %w[authorization_code], skip_authorization: proc do
        true
      end,)

      client.update_attribute :redirect_uri, "urn:ietf:wg:oauth:2.0:oob"

      get :new, params: {
        client_id: client.uid,
        response_type: "code",
        redirect_uri: client.redirect_uri,
      }
    end

    it "redirects immediately" do
      expect(response).to be_redirect
      expect(response.location)
        .to match(%r{/oauth/authorize/native\?code=#{Doorkeeper::AccessGrant.first.token}})
    end

    it "issues a grant" do
      expect(Doorkeeper::AccessGrant.count).to be 1
    end

    it "does not issue a token" do
      expect(Doorkeeper::AccessToken.count).to be 0
    end

    context "with use_url_path_for_native_authorization" do
      around(:each) do |example|
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          allow_oob_redirect_uris true
          use_url_path_for_native_authorization
        end

        Rails.application.reload_routes!

        example.run

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
        end

        Rails.application.reload_routes!
      end

      it "redirects immediately" do
        expect(response).to be_redirect
        expect(response.location).to match(/oauth\/authorize\/#{Doorkeeper::AccessGrant.first.token}/)
      end

      it "issues a grant" do
        expect(Doorkeeper::AccessGrant.count).to be 1
      end

      it "does not issue a token" do
        expect(Doorkeeper::AccessToken.count).to be 0
      end
    end
  end

  describe "GET #new with skip_authorization true" do
    before do
      allow(Doorkeeper.config).to receive(:skip_authorization).and_return(proc do
        true
      end)

      get :new, params: params
    end

    context "without response_mode parameter" do
      let(:params) do
        {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "redirects immediately" do
        expect(response).to be_redirect
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to be 1
      end

      it "includes token type in fragment" do
        expect(response.query_params["token_type"]).to eq("Bearer")
      end

      it "includes token expiration in fragment" do
        expect(response.query_params["expires_in"].to_i).to eq(1234)
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end

    context "with 'form_post' as response_mode" do
      let(:params) do
        {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders 200 status" do
        expect(response.status).to eq 200
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to be 1
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end
  end

  # RFC 8707: an existing token only stands for the same authorization when it
  # was issued for the same audience, so the pre-authorization skip has to take
  # the requested resource into account as well.
  describe "GET #new with skip_authorization false and a resource indicator" do
    let(:params) do
      {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
        resource: "https://api.example.com/",
      }
    end

    before do
      config_is_set(:resource_indicator_validator, ->(_indicators, _client) { true })
      client.update_attribute(:confidential, true)
    end

    def existing_token_bound_to(resource)
      FactoryBot.create(
        :access_token,
        application_id: client.id,
        resource_owner_id: user.id,
        resource_owner_type: user.class.name,
        scopes: "default",
        resource: resource,
      )
    end

    it "skips the authorization when a token for the same resource exists" do
      existing_token_bound_to("https://api.example.com/")

      get :new, params: params

      expect(response).to be_redirect
    end

    it "asks for authorization when the existing token is bound to another resource" do
      existing_token_bound_to("https://other.example.com/")

      get :new, params: params

      expect(response).to be_successful
      expect(controller).to render_with :new
    end
  end

  describe "GET #new with skip_authorization false" do
    let(:params) do
      {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
      }
    end

    before do
      allow(Doorkeeper.config.access_token_model).to receive(:matching_token_for).and_return(true)
      client.update_attribute :confidential, confidential_client

      get :new, params: params
    end

    context "with matching token and confidential application" do
      let(:confidential_client) { true }

      it "redirects immediately" do
        expect(subject).not_to receive(:render)
        expect(response).to be_redirect
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to be 1
      end
    end

    context "with matching token and non-confidential application" do
      let(:confidential_client) { false }

      it "renders the new view" do
        expect(response).to be_successful
        expect(subject).to render_with :new
      end

      it "doesn't issue a token" do
        expect(Doorkeeper::AccessToken.count).to be 0
      end
    end
  end

  describe "GET #new in API mode" do
    before do
      allow(Doorkeeper.config).to receive(:api_only).and_return(true)

      get :new, params: {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
      }
    end

    it "renders success" do
      expect(response).to be_successful
    end

    it "sets status to pre-authorization" do
      expect(json_response["status"]).to eq(I18n.t("doorkeeper.pre_authorization.status"))
    end

    it "sets correct values" do
      expect(json_response["client_id"]).to eq(client.uid)
      expect(json_response["redirect_uri"]).to eq(client.redirect_uri)
      expect(json_response["state"]).to be_nil
      expect(json_response["response_type"]).to eq("token")
      expect(json_response["scope"]).to eq("default")
    end
  end

  describe "GET #new in API mode with skip_authorization true" do
    before do
      allow(Doorkeeper.configuration).to receive_messages(skip_authorization: proc { true }, api_only: true)

      get :new, params: params
    end

    context "without response_mode parameter" do
      let(:params) do
        {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders success" do
        expect(response).to be_successful
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to be 1
      end

      it "sets status to redirect" do
        expect(JSON.parse(response.body)["status"]).to eq("redirect")
      end

      it "sets redirect_uri to correct value" do
        redirect_uri = JSON.parse(response.body)["redirect_uri"]
        expect(redirect_uri).not_to be_nil
        expect(redirect_uri.match(/token_type=(\w+)&?/)[1]).to eq "Bearer"
        expect(redirect_uri.match(/expires_in=(\d+)&?/)[1].to_i).to eq 1234
        expect(
          redirect_uri.match(/access_token=([a-zA-Z0-9\-_]+)&?/)[1],
        ).to eq Doorkeeper::AccessToken.first.token
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end

    context "with 'form_post' as response_mode" do
      let(:params) do
        {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders success" do
        expect(response).to be_successful
      end

      it "renders correct status" do
        expect(response_json_body["status"]).to eq "post"
      end

      it "renders correct redirect uri" do
        expect(response_json_body["redirect_uri"]).to eq(client.redirect_uri)
      end

      it "includes access token in fragment" do
        expect(response_json_body["body"]["access_token"]).to eq(Doorkeeper::AccessToken.first.token)
      end

      it "includes token type in fragment" do
        expect(response_json_body["body"]["token_type"]).to eq "Bearer"
      end

      it "includes token expiration in fragment" do
        expect(response_json_body["body"]["expires_in"]).to eq 1234
      end

      it "issues a token" do
        expect(Doorkeeper::AccessToken.count).to be 1
      end

      it "issues the token for the current client" do
        expect(Doorkeeper::AccessToken.first.application_id).to eq(client.id)
      end

      it "issues the token for the current resource owner" do
        expect(Doorkeeper::AccessToken.first.resource_owner_id).to eq(user.id)
      end
    end
  end

  describe "GET #new with errors" do
    context "without valid params" do
      before do
        default_scopes_exist :public
        get :new, params: { an_invalid: "request" }
      end

      it "does not redirect" do
        expect(response).not_to be_redirect
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "when user cannot access application" do
      before do
        allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false })

        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "does not redirect" do
        expect(response).not_to be_redirect
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    # The registered redirect_uri is nil (not "") when the application was
    # created outside the HTML form, e.g. over console or API, under
    # allow_blank_redirect_uri.
    context "when a redirect_uri is provided but the client registered none" do
      before do
        allow(Doorkeeper.config).to receive(:allow_blank_redirect_uri?).and_return(true)
        client.update!(redirect_uri: nil)

        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: "https://app.example.com/callback",
        }
      end

      it "answers invalid_redirect_uri" do
        expect(response).not_to be_redirect
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include(ERB::Util.html_escape(translated_error_message(:invalid_redirect_uri)))
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end
  end

  # A record with a script-scheme redirect URI predates the validator's
  # check, or was written around it. Submitting a form whose action is a
  # `javascript:` URL evaluates it in the page that owns the form, and the
  # form_post page is served from this origin, so every path that renders it
  # has to refuse such a URI first.
  describe "with a registered redirect URI of a script scheme" do
    let(:script_uri) { "javascript://example.com/%0aalert(document.cookie)" }
    let(:params) do
      {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: script_uri,
        response_mode: "form_post",
      }
    end
    let(:expected_error) { ERB::Util.html_escape(translated_error_message(:invalid_redirect_uri)) }

    before { client.update_column(:redirect_uri, script_uri) }

    shared_examples "refuses the request" do
      it "answers invalid_redirect_uri without redirecting" do
        expect(response).not_to be_redirect
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include(expected_error)
      end

      it "does not render the form_post page" do
        expect(response.body).not_to include("redirect_form")
        expect(response.body).not_to include(script_uri)
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "when the resource owner would be asked for consent" do
      before { get :new, params: params }

      include_examples "refuses the request"
    end

    context "when the resource owner approves" do
      # #create answers its errors as JSON, so the description is not HTML-escaped.
      let(:expected_error) { translated_error_message(:invalid_redirect_uri) }

      before { post :create, params: params }

      include_examples "refuses the request"
    end

    context "with skip_authorization true" do
      before do
        allow(Doorkeeper.config).to receive(:skip_authorization).and_return(proc { true })
        get :new, params: params
      end

      include_examples "refuses the request"
    end

    context "with handle_auth_errors :redirect and a rejected scope" do
      before do
        config_is_set(:handle_auth_errors, :redirect)
        default_scopes_exist :public
        get :new, params: params.merge(scope: "invalid")
      end

      include_examples "refuses the request"
    end
  end

  describe "GET #new with validate_client_before_resource_owner_authentication" do
    before do
      allow(Doorkeeper.config).to receive(:validate_client_before_resource_owner_authentication?).and_return(true)
    end

    context "when the client is not registered" do
      it "refuses the request without authenticating the resource owner" do
        allow(Doorkeeper.config)
          .to receive(:authenticate_resource_owner)
          .and_return(->(*) { raise "resource owner authentication must not run" })

        get :new, params: { client_id: "unknown", response_type: "token" }

        expect(response).not_to be_redirect
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to include(ERB::Util.html_escape(translated_error_message(:invalid_client)))
      end

      it "renders a JSON error in API mode" do
        allow(Doorkeeper.configuration).to receive(:api_only).and_return(true)

        get :new, params: { client_id: "unknown", response_type: "token" }

        expect(response).to have_http_status(:unauthorized)
        expect(response_json_body["error"]).to eq("invalid_client")
      end

      it "raises with handle_auth_errors :raise" do
        allow(Doorkeeper.configuration).to receive(:handle_auth_errors).and_return(:raise)

        expect do
          get :new, params: { client_id: "unknown", response_type: "token" }
        end.to raise_error(Doorkeeper::Errors::InvalidClient)
      end
    end

    context "when the request is valid" do
      # Regression: the pre-authentication check builds a PreAuthorization
      # without a resource owner. It must not leak into @pre_auth, or a
      # configured authorize_resource_owner_for_client hook would see a nil
      # owner and refuse the request with access_denied.
      it "authorizes with an authorize_resource_owner_for_client hook that requires the owner" do
        allow(Doorkeeper.configuration)
          .to receive(:authorize_resource_owner_for_client)
          .and_return(->(_client, owner) { owner == user })

        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Authorize")
      end
    end
  end

  describe "GET #new with a host application overriding #validate_client" do
    # A host app that has to refuse clients on its own terms (an allow-list, a
    # registry lookup) subclasses the controller and calls +super+ first. It is
    # given #client_pre_auth so it does not have to build a second
    # PreAuthorization — and so it never touches #pre_auth, which would
    # authenticate the resource owner and defeat the point of the option.
    controller(described_class) do
      private

      def validate_client
        super
        return if performed?
        return if client_pre_auth.client.application.uid == allowed_client_uid

        head :forbidden
      end
    end

    before do
      allow(Doorkeeper.config).to receive_messages(
        validate_client_before_resource_owner_authentication?: true,
        authenticate_resource_owner: ->(*) { raise "resource owner authentication must not run" },
      )
      allow(controller).to receive(:allowed_client_uid).and_return(client.uid)
      routes.draw { get "new" => "doorkeeper/authorizations#new" }
    end

    it "still refuses an unknown client with Doorkeeper's own error" do
      get :new, params: { client_id: "unknown", response_type: "token" }

      expect(response).to have_http_status(:unauthorized)
    end

    it "lets the override refuse a registered client before authentication" do
      allow(controller).to receive(:allowed_client_uid).and_return("something-else")

      get :new, params: {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
      }

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET #new in API mode with errors" do
    before do
      allow(Doorkeeper.configuration).to receive(:api_only).and_return(true)
      default_scopes_exist :public
    end

    context "without valid params" do
      before do
        get :new, params: { an_invalid: "request" }
      end

      it "renders bad request" do
        expect(response).to have_http_status(:bad_request)
      end

      it "includes error in body" do
        expect(response_json_body["error"]).to eq("invalid_request")
      end

      it "includes error description in body" do
        expect(response_json_body["error_description"])
          .to eq(translated_invalid_request_error_message(:missing_param, :client_id))
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "when user cannot access application" do
      before do
        allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false })

        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders bad request" do
        expect(response).to have_http_status(:bad_request)
      end

      it "includes error in body" do
        expect(response_json_body["error"]).to eq("access_denied")
      end

      it "includes error description in body" do
        expect(response_json_body["error_description"])
          .to eq(translated_error_message(:access_denied))
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "with 'form_post' as response_mode" do
      before do
        post :create, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders 400 error" do
        expect(response.status).to eq 400
      end

      it "renders correct status" do
        expect(response_json_body["status"]).to eq "post"
      end

      it "renders correct redirect uri" do
        expect(response_json_body["redirect_uri"]).to eq(client.redirect_uri)
      end

      it "includes access token in fragment" do
        expect(response_json_body["body"]["access_token"]).to be_nil
      end

      it "includes token type in fragment" do
        expect(response_json_body["body"]["error"]).to eq "invalid_scope"
      end

      it "includes token expiration in fragment" do
        expect(response_json_body["body"]["error_description"]).not_to be_nil
      end

      it "does not issue any access token" do
        expect(Doorkeeper::AccessToken.all).to be_empty
      end
    end
  end

  describe "GET #new with errors with handle_auth_errors :redirect" do
    before { config_is_set(:handle_auth_errors, :redirect) }

    context "without valid params" do
      before do
        default_scopes_exist :public
        get :new, params: { an_invalid: "request" }
      end

      it "does not redirect" do
        expect(response).not_to be_redirect
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "when invalid scope" do
      before do
        default_scopes_exist :public
        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
          state: "return-this",
        }
      end

      it "redirects to client redirect uri" do
        expect(response).to be_redirect
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "includes error in fragment" do
        expect(response.query_params["error"]).to eq("invalid_scope")
      end

      it "includes error description in fragment" do
        expect(response.query_params["error_description"]).to eq(translated_error_message(:invalid_scope))
      end

      it "includes state in fragment" do
        expect(response.query_params["state"]).to eq("return-this")
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "when invalid scope with form_post response mode" do
      before do
        default_scopes_exist :public
        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          scope: "invalid",
          redirect_uri: client.redirect_uri,
          state: "return-this",
          response_mode: "form_post",
        }
      end

      it "renders the form_post page" do
        expect(response.status).to eq(200)
      end

      it "includes the error in the redirect post" do
        expect(response.body).to include("invalid_scope")
      end
    end

    context "when invalid redirect_uri" do
      before do
        default_scopes_exist :public
        get :new, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: "invalid",
        }
      end

      it "does not redirect" do
        expect(response).not_to be_redirect
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end

    context "with client_id and redirect_uri" do
      before do
        default_scopes_exist :public
        get :new, params: {
          client_id: client.uid,
          redirect_uri: client.redirect_uri,
          response_mode: "fragment",
        }
      end

      it "redirects to client redirect uri" do
        expect(response).to be_redirect
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "includes error in fragment" do
        expect(response.query_params["error"]).to eq("invalid_request")
      end

      it "includes error description in fragment" do
        expect(response.query_params["error_description"]).to eq(translated_invalid_request_error_message(:missing_param, :response_type))
      end

      it "does not issue any token" do
        expect(Doorkeeper::AccessGrant.count).to eq 0
        expect(Doorkeeper::AccessToken.count).to eq 0
      end
    end
  end

  describe "GET #new with errors with handle_auth_errors :raise" do
    before { config_is_set(:handle_auth_errors, :raise) }

    context "without valid params" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidRequest error" do
        expect { get :new, params: { an_invalid: "request" } }.to raise_error(Doorkeeper::Errors::InvalidRequest)
      end

      it "does not issue any token" do
        expect do
          get :new, params: { an_invalid: "request" }
        rescue Doorkeeper::Errors::InvalidRequest
        end.not_to change(Doorkeeper::AccessGrant, :count)

        expect do
          get :new, params: { an_invalid: "request" }
        rescue Doorkeeper::Errors::InvalidRequest
        end.not_to change(Doorkeeper::AccessToken, :count)
      end
    end

    context "when invalid client_id" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidClient error" do
        expect { get :new, params: { client_id: "invalid" } }.to raise_error(Doorkeeper::Errors::InvalidClient)
      end
    end

    context "when invalid scope" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidScope error" do
        expect do
          get :new, params: {
            client_id: client.uid,
            response_type: "token",
            scope: "invalid",
            redirect_uri: client.redirect_uri,
            state: "return-this",
          }
        end.to raise_error(Doorkeeper::Errors::InvalidScope)
      end
    end

    context "when invalid redirect_uri" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidRedirectUri error" do
        expect do
          get :new, params: {
            client_id: client.uid,
            response_type: "token",
            redirect_uri: "invalid",
          }
        end.to raise_error(Doorkeeper::Errors::InvalidRedirectUri)
      end
    end
  end

  describe "POST #create with errors with handle_auth_errors :raise" do
    before { config_is_set(:handle_auth_errors, :raise) }

    context "without valid params" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidRequest error" do
        expect { post :create, params: { an_invalid: "request" } }.to raise_error(Doorkeeper::Errors::InvalidRequest)
      end

      it "does not issue any token" do
        expect do
          post :create, params: { an_invalid: "request" }
        rescue Doorkeeper::Errors::InvalidRequest
        end.not_to change(Doorkeeper::AccessGrant, :count)

        expect do
          post :create, params: { an_invalid: "request" }
        rescue Doorkeeper::Errors::InvalidRequest
        end.not_to change(Doorkeeper::AccessToken, :count)
      end
    end

    context "when invalid client_id" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidClient error" do
        expect { post :create, params: { client_id: "invalid" } }.to raise_error(Doorkeeper::Errors::InvalidClient)
      end
    end

    context "when invalid scope" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidScope error" do
        expect do
          post :create, params: {
            client_id: client.uid,
            response_type: "token",
            scope: "invalid",
            redirect_uri: client.redirect_uri,
            state: "return-this",
          }
        end.to raise_error(Doorkeeper::Errors::InvalidScope)
      end
    end

    context "when invalid redirect_uri" do
      before do
        default_scopes_exist :public
      end

      it "raises InvalidRedirectUri error" do
        expect do
          post :create, params: {
            client_id: client.uid,
            response_type: "token",
            redirect_uri: "invalid",
          }
        end.to raise_error(Doorkeeper::Errors::InvalidRedirectUri)
      end
    end
  end

  describe "GET #new with callbacks" do
    include_context "with oob redirect uris allowed"

    after do
      client.update_attribute :redirect_uri, "urn:ietf:wg:oauth:2.0:oob"
      get :new, params: { client_id: client.uid, response_type: "token", redirect_uri: client.redirect_uri }
    end

    describe "when authorizing" do
      before do
        allow(Doorkeeper.configuration).to receive(:skip_authorization).and_return(proc { true })
      end

      it "calls :before_successful_authorization callback" do
        expect(Doorkeeper.configuration)
          .to receive_message_chain(:before_successful_authorization, :call)
          .with(instance_of(described_class), instance_of(Doorkeeper::OAuth::Hooks::Context))
      end

      it "calls :after_successful_authorization callback" do
        expect(Doorkeeper.configuration)
          .to receive_message_chain(:after_successful_authorization, :call)
          .with(instance_of(described_class), instance_of(Doorkeeper::OAuth::Hooks::Context))
      end
    end

    describe "when not authorizing" do
      before do
        allow(Doorkeeper.configuration).to receive(:skip_authorization).and_return(proc { false })
      end

      it "does not call :before_successful_authorization callback" do
        expect(Doorkeeper.configuration).not_to receive(:before_successful_authorization)
      end

      it "does not call :after_successful_authorization callback" do
        expect(Doorkeeper.configuration).not_to receive(:after_successful_authorization)
      end
    end

    describe "when not authorizing in api mode" do
      before do
        allow(Doorkeeper.configuration).to receive_messages(skip_authorization: proc { false }, api_only: true)
      end

      it "does not call :before_successful_authorization callback" do
        expect(Doorkeeper.configuration).not_to receive(:before_successful_authorization)
      end

      it "does not call :after_successful_authorization callback" do
        expect(Doorkeeper.configuration).not_to receive(:after_successful_authorization)
      end
    end
  end

  describe "authorize response memoization" do
    it "memoizes the result of the authorization" do
      pre_auth = double(:pre_auth, authorizable?: true)
      allow(subject).to receive(:pre_auth) { pre_auth }
      strategy = double(:strategy, authorize: true)
      expect(strategy).to receive(:authorize).once
      allow(subject).to receive(:strategy) { strategy }
      allow(subject).to receive(:create) do
        2.times { subject.send :authorize_response }
        subject.render json: {}, status: :ok
      end

      post :create
    end
  end

  describe "strong parameters" do
    it "ignores non-scalar scope parameter" do
      get :new, params: {
        client_id: client.uid,
        response_type: "token",
        redirect_uri: client.redirect_uri,
        scope: { "0" => "profile" },
      }

      expect(response).to be_successful
    end
  end

  describe "DELETE #destroy" do
    context "without form_post response mode" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "redirects" do
        expect(response).to be_redirect
      end

      it "redirects to client redirect uri" do
        expect(response.location).to match(/^#{client.redirect_uri}/)
      end

      it "includes error in fragment" do
        expect(response.query_params["error"]).to eq("access_denied")
      end
    end

    context "with form_post response mode" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "redirects after authorization" do
        expect(response.status).to eq(200)
      end

      it "includes the error in the redirect post" do
        expect(response.body).to include("access_denied")
      end
    end

    context "with invalid params" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "blabla",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders the error page correctly" do
        expect(response.status).to eq(200)
      end

      it "includes the error in the page" do
        expect(response.body).to include(
          translated_error_message(:unsupported_grant_type),
        )
      end
    end
  end

  describe "DELETE #destroy in API mode" do
    before do
      allow(Doorkeeper.config).to receive(:api_only).and_return(true)
    end

    context "without form_post response mode" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
        }
      end

      it "renders bad request" do
        expect(response).to have_http_status(:bad_request)
      end

      it "includes access_denied in the redirect uri" do
        expect(response_json_body["redirect_uri"].match(/error=(\w+)&?/)[1]).to eq("access_denied")
      end
    end

    context "with form_post response mode" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "token",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
        }
      end

      it "renders bad request" do
        expect(response).to have_http_status(:bad_request)
      end

      it "includes the correct redirect uri" do
        expect(response_json_body["redirect_uri"]).to eq(client.redirect_uri)
      end

      it "includes access_denied in the body" do
        expect(response_json_body["body"]["error"]).to eq("access_denied")
      end
    end

    context "with invalid params" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          response_type: "blabla",
          redirect_uri: client.redirect_uri,
          response_mode: "form_post",
          state: "return-this",
        }
      end

      it "renders bad request" do
        expect(response).to have_http_status(:bad_request)
      end

      it "includes the error and the authorization request state in the body" do
        expect(response_json_body["error"]).to eq("unsupported_grant_type")
        expect(response_json_body["state"]).to eq("return-this")
      end
    end
  end

  # DELETE /oauth/authorize built its access_denied response straight from the
  # request parameters: the client, the redirect URI and the response type were
  # never validated. An unregistered redirect_uri was therefore honoured and the
  # authenticated user redirected to it, carrying the OAuth `state`.
  describe "DELETE #destroy client and redirect URI validation" do
    let(:attacker_uri) { "https://attacker.example.com/cb" }

    shared_examples "a refused deny request" do
      it "does not redirect the user agent" do
        expect(response).not_to be_redirect
      end

      it "does not hand the unvalidated redirect URI back to the caller" do
        expect(response.body).not_to include("attacker.example.com")
      end
    end

    context "without a client_id" do
      before do
        delete :destroy, params: {
          redirect_uri: attacker_uri,
          response_type: "token",
          state: "state",
        }
      end

      it_behaves_like "a refused deny request"

      it "answers invalid_request" do
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include(
          translated_invalid_request_error_message(:missing_param, :client_id),
        )
      end
    end

    context "with an unknown client_id" do
      before do
        delete :destroy, params: {
          client_id: "unknown",
          redirect_uri: attacker_uri,
          response_type: "token",
        }
      end

      it_behaves_like "a refused deny request"

      it "answers invalid_client" do
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to include(translated_error_message(:invalid_client))
      end
    end

    context "with a registered client and an unregistered redirect_uri" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: attacker_uri,
          response_type: "token",
          state: "state",
        }
      end

      it_behaves_like "a refused deny request"

      it "answers invalid_redirect_uri" do
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include(ERB::Util.html_escape(translated_error_message(:invalid_redirect_uri)))
      end
    end

    context "with response_mode=form_post and an unregistered redirect_uri" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: attacker_uri,
          response_type: "token",
          response_mode: "form_post",
        }
      end

      it_behaves_like "a refused deny request"

      it "does not render the auto-submitting form" do
        expect(response.body).not_to include("access_denied")
      end
    end

    context "without a redirect_uri" do
      before do
        delete :destroy, params: { client_id: client.uid, response_type: "token" }
      end

      it "renders invalid_redirect_uri instead of raising URI::InvalidURIError" do
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include(ERB::Util.html_escape(translated_error_message(:invalid_redirect_uri)))
      end
    end

    context "when in API mode" do
      before do
        allow(Doorkeeper.config).to receive(:api_only).and_return(true)

        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: attacker_uri,
          response_type: "token",
          state: "state",
        }
      end

      it_behaves_like "a refused deny request"

      it "answers invalid_redirect_uri as JSON" do
        expect(response).to have_http_status(:bad_request)
        expect(response_json_body["error"]).to eq("invalid_redirect_uri")
        expect(response_json_body).not_to have_key("redirect_uri")
      end
    end

    context "when handle_auth_errors is :raise" do
      before do
        allow(Doorkeeper.config).to receive_messages(raise_on_errors?: true, redirect_on_errors?: false)
      end

      it "raises instead of redirecting" do
        expect do
          delete :destroy, params: {
            client_id: client.uid,
            redirect_uri: attacker_uri,
            response_type: "token",
          }
        end.to raise_error(Doorkeeper::Errors::InvalidRedirectUri)
      end
    end

    context "when handle_auth_errors is :redirect" do
      before do
        allow(Doorkeeper.config).to receive(:redirect_on_errors?).and_return(true)

        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: attacker_uri,
          response_type: "token",
        }
      end

      it_behaves_like "a refused deny request"
    end

    context "with a registered client and a registered redirect_uri" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: client.redirect_uri,
          response_type: "token",
          state: "state",
        }
      end

      it "still denies through the client redirect URI" do
        expect(response).to be_redirect
        expect(response.location).to match(/^#{client.redirect_uri}/)
        expect(response.query_params["error"]).to eq("access_denied")
        expect(response.query_params["state"]).to eq("state")
      end
    end

    context "with the authorization code flow enabled" do
      before do
        allow(Doorkeeper.config).to receive(:grant_flows).and_return(%w[authorization_code implicit])
      end

      it "still denies through the client redirect URI" do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: client.redirect_uri,
          response_type: "code",
          state: "state",
        }

        expect(response).to be_redirect
        expect(response.location).to start_with("#{client.redirect_uri}?")
        expect(response.location).to include("error=access_denied")
      end

      it "refuses a deny request for an unregistered redirect_uri" do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: attacker_uri,
          response_type: "code",
        }

        expect(response).not_to be_redirect
      end
    end
  end

  # `Doorkeeper::Request.authorization_strategy` resolved an unregistered
  # response_type through a `constantize` fallback, so the deny path - the only
  # one that reaches it without validating the response type - turned
  # `response_type` into any constant under `Doorkeeper::Request`, token
  # endpoint strategies included.
  describe "DELETE #destroy response type resolution" do
    %w[password client_credentials refresh_token authorization_code].each do |response_type|
      context "with response_type=#{response_type}" do
        let(:strategy) { "Doorkeeper::Request::#{response_type.camelize}".constantize }

        it "does not resolve the token endpoint strategy" do
          expect(strategy).not_to receive(:new)

          delete :destroy, params: {
            client_id: client.uid,
            redirect_uri: client.redirect_uri,
            response_type: response_type,
          }

          expect(response).not_to be_redirect
          expect(response.body).to include(translated_error_message(:unsupported_grant_type))
        end
      end
    end

    context "with an unknown response_type" do
      before do
        delete :destroy, params: {
          client_id: client.uid,
          redirect_uri: client.redirect_uri,
          response_type: "totally_unknown",
        }
      end

      it "renders the error page" do
        expect(response).not_to be_redirect
        expect(response.body).to include(translated_error_message(:unsupported_grant_type))
      end
    end
  end

  # A resource_indicator_validator configured without the migration that adds
  # the `resource` column used to raise MissingResourceColumn out of
  # Authorization::Code and Authorization::Token, which this controller does
  # not rescue: an operator's misconfiguration reached the client as a 500,
  # triggered by a parameter any client can send.
  describe "POST #create when the resource column is missing" do
    before do
      config_is_set(:resource_indicator_validator, ->(_indicators, _client) { true })
      allow(Doorkeeper.config.access_grant_model).to receive(:resource_indicators_supported?).and_return(false)
      allow(Doorkeeper.config.access_token_model).to receive(:resource_indicators_supported?).and_return(false)
    end

    def authorization_code_flow!
      allow(Doorkeeper.config).to receive_messages(
        grant_flows: ["authorization_code"],
        authenticate_resource_owner: ->(_) { authenticator_method },
      )
      allow(controller).to receive(:authenticator_method).and_return(user)
    end

    def query_error
      Rack::Utils.parse_query(URI.parse(response.location).query)["error"]
    end

    it "redirects an authorization code request with server_error" do
      authorization_code_flow!

      expect do
        post :create, params: {
          client_id: client.uid, response_type: "code",
          redirect_uri: client.redirect_uri, resource: "https://api.example.com/",
        }
      end.not_to raise_error

      expect(response).to be_redirect
      expect(query_error).to eq("server_error")
    end

    it "redirects an implicit request with server_error on the fragment" do
      expect do
        post :create, params: {
          client_id: client.uid, response_type: "token",
          redirect_uri: client.redirect_uri, resource: "https://api.example.com/",
        }
      end.not_to raise_error

      expect(response).to be_redirect
      expect(response.query_params["error"]).to eq("server_error")
    end

    it "issues no grant or token" do
      authorization_code_flow!

      post :create, params: {
        client_id: client.uid, response_type: "code",
        redirect_uri: client.redirect_uri, resource: "https://api.example.com/",
      }

      expect(Doorkeeper::AccessGrant.count).to eq(0)
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    it "still authorizes a request that asks for no resource" do
      authorization_code_flow!

      post :create, params: {
        client_id: client.uid, response_type: "code", redirect_uri: client.redirect_uri,
      }

      expect(response).to be_redirect
      expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to have_key("code")
    end
  end
end
