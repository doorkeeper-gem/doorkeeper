# frozen_string_literal: true

require "spec_helper"

# RFC 9126 Pushed Authorization Requests
RSpec.describe "Pushed authorization request endpoint" do
  before do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      default_scopes :public
      optional_scopes :write
      use_pushed_authorization_requests expires_in: 90
      resource_owner_authenticator { User.first || redirect_to("/sign_in") }
    end
    Rails.application.reload_routes!
    create_resource_owner
  end

  after do
    Doorkeeper.configure { orm DOORKEEPER_ORM }
    Rails.application.reload_routes!
  end

  let(:client) { FactoryBot.create(:application) }
  let(:other_client) { FactoryBot.create(:application) }
  let(:push_params) do
    { response_type: "code", redirect_uri: client.redirect_uri, scope: "public", state: "xyz" }
  end

  def push(params = push_params, as: client)
    post "/oauth/par", params: { client_id: as.uid }.merge(params), headers: { "HTTP_AUTHORIZATION" => basic_auth_header_for_client(as) }
  end

  def pushed_request_uri
    push
    json_response["request_uri"]
  end

  describe "POST /oauth/par" do
    it "stores the request and returns a request_uri (RFC 9126 §2.2)" do
      push

      expect(response).to have_http_status(:created)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(json_response["request_uri"]).to start_with("urn:ietf:params:oauth:request_uri:")
      expect(json_response["expires_in"]).to eq(90)
      expect(json_response["request_uri"]).to match(/\Aurn:ietf:params:oauth:request_uri:[A-Za-z0-9_-]{43}\z/)
      expect(Doorkeeper::PushedAuthorizationRequest.count).to eq(1)
    end

    it "uses client_secret_post authentication" do
      post "/oauth/par", params: push_params.merge(client_id: client.uid, client_secret: client.secret)

      expect(response).to have_http_status(:created)
    end

    it "authenticates the client (RFC 9126 §2)" do
      post "/oauth/par", params: push_params.merge(client_id: client.uid)

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq("invalid_client")
      expect(Doorkeeper::PushedAuthorizationRequest.count).to eq(0)
    end

    it "rejects a request_uri parameter (RFC 9126 §2.1)" do
      push(push_params.merge(request_uri: "urn:ietf:params:oauth:request_uri:abc"))

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request")
    end

    it "validates the request as the authorization endpoint would (RFC 9126 §2.1)" do
      push(push_params.merge(redirect_uri: "https://evil.example/cb"))

      expect(response).to have_http_status(:bad_request)
      # RFC 9126 §2.3: invalid_request stands in where RFC 6749 has no code.
      expect(json_response["error"]).to eq("invalid_request")
      expect(json_response).not_to have_key("iss")
      expect(json_response).not_to have_key("state")
      expect(Doorkeeper::PushedAuthorizationRequest.count).to eq(0)
    end

    it "answers invalid_request for an unsupported code_challenge_method (RFC 9126 §2.3)" do
      push(push_params.merge(code_challenge: "a" * 43, code_challenge_method: "bogus"))

      expect(json_response["error"]).to eq("invalid_request")
    end

    it "requires client_id, whatever the authentication method (RFC 9126 §2.1)" do
      push(push_params.merge(client_id: ""))

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request")
    end

    it "refuses an empty request_uri too (RFC 9126 §2.1)" do
      push(push_params.merge(request_uri: ""))

      expect(json_response["error"]).to eq("invalid_request")
    end

    it "only reads the message body (RFC 9126 §2)" do
      post "/oauth/par?scope=write&redirect_uri=https%3A%2F%2Fevil.example%2Fcb",
           params: { client_id: client.uid }.merge(push_params),
           headers: { "HTTP_AUTHORIZATION" => basic_auth_header_for_client(client) }

      params = Doorkeeper::PushedAuthorizationRequest.last.authorization_params
      expect(params).to include("scope" => "public", "redirect_uri" => client.redirect_uri)
    end

    it "does not keep the client authentication parameters" do
      post "/oauth/par", params: push_params.merge(client_id: client.uid, client_secret: client.secret)

      expect(Doorkeeper::PushedAuthorizationRequest.last.authorization_params).not_to have_key("client_secret")
    end

    it "challenges a client that failed Basic authentication (RFC 6749 §5.2)" do
      post "/oauth/par", params: push_params.merge(client_id: client.uid),
                         headers: { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials(client.uid, "wrong") }

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to start_with("Basic")
    end

    it "answers every other method with 405 (RFC 9126 §2.3)" do
      %i[get put patch delete options head].each do |method|
        process method, "/oauth/par"

        expect(response).to have_http_status(:method_not_allowed), "#{method.upcase} answered #{response.status}"
        expect(response.headers["Allow"]).to eq("POST")
      end
    end

    it "answers server_error without the table" do
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:table_exists?).and_return(false)

      push

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("server_error")
    end

    it "answers an error raised while authenticating the client in the same format" do
      # RFC 6749 §2.3: one authentication method per request.
      post "/oauth/par", params: push_params.merge(client_id: client.uid, client_secret: client.secret),
                         headers: { "HTTP_AUTHORIZATION" => basic_auth_header_for_client(client) }

      expect(response).to have_http_status(:bad_request)
      expect(json_response).to eq(
        "error" => "invalid_request",
        "error_description" => I18n.t("doorkeeper.errors.messages.invalid_request.multiple_client_auth_methods"),
      )
    end

    it "raises the error with handle_auth_errors :raise" do
      config_is_set(:handle_auth_errors, :raise)

      expect { push(push_params.merge(scope: "nope")) }.to raise_error(Doorkeeper::Errors::InvalidScope)
    end

    it "answers invalid_scope" do
      push(push_params.merge(scope: "nope"))

      expect(json_response["error"]).to eq("invalid_scope")
    end

    it "does not need a resource owner" do
      config_is_set(:authorize_resource_owner_for_client, ->(*) { raise "no owner yet" })

      push

      expect(response).to have_http_status(:created)
    end
  end

  describe "GET /oauth/authorize with a request_uri" do
    it "uses the pushed parameters, not the ones the request carries (RFC 9126 §4)" do
      uri = pushed_request_uri

      get "/oauth/authorize", params: { client_id: client.uid, request_uri: uri, scope: "write", redirect_uri: "https://evil.example/cb" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(client.redirect_uri)
      expect(response.body).not_to include("evil.example")
      expect(response.body).to include(%(name="request_uri" value="#{uri}"))
    end

    it "is not used up by showing the consent page, as sign in may intervene" do
      uri = pushed_request_uri

      2.times do
        get "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
        expect(response).to have_http_status(:ok)
      end
    end

    it "is single use (RFC 9126 §4)" do
      uri = pushed_request_uri

      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to redirect_to(/\A#{Regexp.escape(client.redirect_uri)}\?code=.+&state=xyz/)
      expect(Doorkeeper::AccessGrant.count).to eq(1)

      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
      expect(Doorkeeper::AccessGrant.count).to eq(1)
    end

    it "is used up when the request is denied" do
      uri = pushed_request_uri

      delete "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
      expect(response).to redirect_to(/error=access_denied/)
      expect(Doorkeeper::PushedAuthorizationRequest.count).to eq(0)
    end

    it "issues no code when the request_uri expires while the request is processed (RFC 9126 §4)" do
      uri = pushed_request_uri
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:find_valid).and_wrap_original do |find_valid, *args|
        find_valid.call(*args).tap { |pushed| pushed.class.where(id: pushed.id).update_all(expires_at: 1.second.ago) }
      end

      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request_uri")
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "raises when a concurrent request used the request_uri first, with handle_auth_errors :raise" do
      config_is_set(:handle_auth_errors, :raise)
      uri = pushed_request_uri
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:find_valid).and_wrap_original do |find_valid, *args|
        find_valid.call(*args).tap { |pushed| Doorkeeper::PushedAuthorizationRequest.where(id: pushed.id).delete_all }
      end

      expect do
        post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
      end.to raise_error(Doorkeeper::Errors::InvalidRequestUri)
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "does not deny a request_uri a concurrent request used first (RFC 9126 §4)" do
      uri = pushed_request_uri
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:find_valid).and_wrap_original do |find_valid, *args|
        find_valid.call(*args).tap { |pushed| Doorkeeper::PushedAuthorizationRequest.where(id: pushed.id).delete_all }
      end

      delete "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(response).not_to be_redirect
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
    end

    it "is bound to the client it was issued to (RFC 9126 §4)" do
      uri = pushed_request_uri

      get "/oauth/authorize", params: { client_id: other_client.uid, request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
    end

    it "refuses an expired request_uri" do
      uri = pushed_request_uri
      Doorkeeper::PushedAuthorizationRequest.update_all(expires_at: 1.minute.ago)

      get "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to have_http_status(:bad_request)
    end

    it "refuses an unknown request_uri" do
      get "/oauth/authorize", params: { client_id: client.uid, request_uri: "urn:ietf:params:oauth:request_uri:nope" }

      expect(response).to have_http_status(:bad_request)
    end

    it "refuses a request_uri that is not one of this server's" do
      get "/oauth/authorize", params: { client_id: client.uid, request_uri: "https://client.example/request.jwt" }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
    end

    it "refuses a request_uri without client_id (RFC 9126 §4)" do
      uri = pushed_request_uri

      get "/oauth/authorize", params: { request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
    end

    it "refuses a request_uri for an unknown client" do
      uri = pushed_request_uri

      get "/oauth/authorize", params: { client_id: "unknown", request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request_uri"))
    end

    it "answers server_error without the table" do
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:table_exists?).and_return(false)

      get "/oauth/authorize", params: { client_id: client.uid, request_uri: "urn:ietf:params:oauth:request_uri:abc" }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.server_error"))
    end

    it "raises the error with handle_auth_errors :raise" do
      config_is_set(:handle_auth_errors, :raise)

      expect do
        get "/oauth/authorize", params: { client_id: client.uid, request_uri: "urn:ietf:params:oauth:request_uri:nope" }
      end.to raise_error(Doorkeeper::Errors::InvalidRequestUri)
    end

    it "issues no code when a concurrent request used the request_uri first (RFC 9126 §4)" do
      uri = pushed_request_uri
      # The other request consumes it between this one's lookup and its answer.
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:find_valid).and_wrap_original do |find_valid, *args|
        find_valid.call(*args).tap { |pushed| Doorkeeper::PushedAuthorizationRequest.where(id: pushed.id).delete_all }
      end

      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request_uri")
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "lets the code be exchanged" do
      uri = pushed_request_uri
      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
      code = Rack::Utils.parse_query(URI.parse(response.location).query)["code"]

      post "/oauth/token", params: token_endpoint_params(code: code, client: client, redirect_uri: client.redirect_uri)

      expect(json_response).to include("access_token")
    end
  end

  describe "require_pushed_authorization_requests" do
    before { config_is_set(:require_pushed_authorization_requests, true) }

    it "refuses a request that was not pushed" do
      get "/oauth/authorize", params: { client_id: client.uid, response_type: "code", redirect_uri: client.redirect_uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required"))
    end

    it "accepts a pushed one" do
      get "/oauth/authorize", params: { client_id: client.uid, request_uri: pushed_request_uri }

      expect(response).to have_http_status(:ok)
    end
  end

  context "with out-of-band redirect URIs and PAR required" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_scopes :public
        allow_oob_redirect_uris true
        use_pushed_authorization_requests required: true
        resource_owner_authenticator { User.first }
      end
      Rails.application.reload_routes!
      client.update!(redirect_uri: "urn:ietf:wg:oauth:2.0:oob")
    end

    it "shows the issued code, which is not a new authorization request" do
      uri = pushed_request_uri
      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }
      expect(response).to redirect_to(%r{/oauth/authorize/native\?code=})

      get response.location

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(Rack::Utils.parse_query(URI.parse(request.url).query)["code"])
    end
  end

  describe "per-client require_pushed_authorization_requests (RFC 9126 §4, §6)" do
    before { client.update!(require_pushed_authorization_requests: true) }

    it "refuses a request from that client that was not pushed" do
      get "/oauth/authorize", params: { client_id: client.uid, response_type: "code", redirect_uri: client.redirect_uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required"))
      expect(response).not_to be_redirect
    end

    it "accepts a pushed one" do
      get "/oauth/authorize", params: { client_id: client.uid, request_uri: pushed_request_uri }

      expect(response).to have_http_status(:ok)
    end

    it "still refuses a request that was not pushed without the PAR table" do
      allow(Doorkeeper::PushedAuthorizationRequest).to receive(:table_exists?).and_return(false)

      get "/oauth/authorize", params: { client_id: client.uid, response_type: "code", redirect_uri: client.redirect_uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required"))
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "answers a request without client_id as before" do
      get "/oauth/authorize", params: { response_type: "code", redirect_uri: client.redirect_uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request.missing_param", value: "client_id"))
    end

    it "is asked of the configured application model, so a custom one can decide" do
      custom_application_class = Class.new(Doorkeeper::Application) do
        def self.name
          "PushOnlyApplication"
        end

        def require_pushed_authorization_requests?
          true
        end
      end
      stub_const("PushOnlyApplication", custom_application_class)
      config_is_set(:application_class, "PushOnlyApplication")
      Doorkeeper.config.clear_cache!

      get "/oauth/authorize", params: { client_id: other_client.uid, response_type: "code", redirect_uri: other_client.redirect_uri }

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required"))
    ensure
      Doorkeeper.config.clear_cache!
    end

    it "leaves other clients alone" do
      get "/oauth/authorize", params: { client_id: other_client.uid, response_type: "code", redirect_uri: other_client.redirect_uri }

      expect(response).to have_http_status(:ok)
    end

    it "does not change the server metadata" do
      get "/.well-known/oauth-authorization-server"

      expect(json_response["require_pushed_authorization_requests"]).to be(false)
    end
  end

  describe "pushed_authorization_request_class" do
    let(:custom_class) do
      # A host model, like FakeCustomModel in config_spec: an engine spec has no ApplicationRecord.
      Class.new(::ActiveRecord::Base) do # rubocop:disable Rails/ApplicationRecord
        include Doorkeeper::Orm::ActiveRecord::Mixins::PushedAuthorizationRequest

        def self.name
          "CustomPushedAuthorizationRequest"
        end
      end
    end

    before do
      stub_const("CustomPushedAuthorizationRequest", custom_class)
      config_is_set(:pushed_authorization_request_class, "CustomPushedAuthorizationRequest")
      Doorkeeper.config.clear_cache!
    end

    after { Doorkeeper.config.clear_cache! }

    it "stores and uses up pushed requests through the configured model" do
      expect(custom_class).to receive(:push!).and_call_original
      uri = pushed_request_uri

      expect(custom_class).to receive(:find_valid).and_call_original
      post "/oauth/authorize", params: { client_id: client.uid, request_uri: uri }

      expect(response).to redirect_to(/code=/)
      expect(custom_class.count).to eq(0)
    end
  end

  describe "metadata (RFC 9126 §5)" do
    it "advertises the endpoint" do
      get "/.well-known/oauth-authorization-server"

      expect(json_response["pushed_authorization_request_endpoint"]).to end_with("/oauth/par")
      expect(json_response["require_pushed_authorization_requests"]).to be(false)
    end
  end

  context "when not enabled" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_scopes :public
        resource_owner_authenticator { User.first }
      end
      Rails.application.reload_routes!
    end

    it "ignores the per-client flag, which the client could not satisfy" do
      client.update!(require_pushed_authorization_requests: true)

      get "/oauth/authorize", params: { client_id: client.uid, response_type: "code", redirect_uri: client.redirect_uri }

      expect(response).to have_http_status(:ok)
    end

    it "has no endpoint and advertises nothing" do
      expect { post "/oauth/par" }.to raise_error(ActionController::RoutingError)
      get "/.well-known/oauth-authorization-server"
      expect(json_response).not_to have_key("pushed_authorization_request_endpoint")
    end
  end
end
