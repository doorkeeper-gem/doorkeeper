# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::PreAuthorization do
  subject(:pre_auth) do
    described_class.new(server, attributes)
  end

  let(:server) do
    server = Doorkeeper.configuration
    allow(server).to receive_messages(default_scopes: Doorkeeper::OAuth::Scopes.from_string("default"), optional_scopes: Doorkeeper::OAuth::Scopes.from_string("public profile"))
    server
  end

  let(:application) { FactoryBot.create(:application, redirect_uri: "https://app.com/callback") }
  let(:client) { Doorkeeper::OAuth::Client.find(application.uid) }

  let(:attributes) do
    {
      client_id: client.uid,
      response_type: "code",
      redirect_uri: "https://app.com/callback",
      state: "save-this",
      current_resource_owner: Object.new,
    }
  end

  it "must validate redirect_uri before client_supports_grant_flow and resource_owner_authorize_for_client, so that non-redirectable errors are checked first" do
    validation_attributes = described_class.validations.map { |validation| validation[:attribute] }

    expect(validation_attributes).to eq(%i[
      client_id
      client
      redirect_uri
      client_supports_grant_flow
      resource_owner_authorize_for_client
      params
      response_type
      response_mode
      scopes
      code_challenge
      code_challenge_method
      pkce_storage
      resource_indicators
      resource_indicator_storage
    ])
  end

  it "is authorizable when request is valid" do
    expect(pre_auth).to be_authorizable
  end

  describe "#preload_client" do
    it "uses a matching client without looking it up again" do
      resolved_client = client
      expect(Doorkeeper::OAuth::Client).not_to receive(:find)

      expect(pre_auth.preload_client(resolved_client)).to be(pre_auth)
      expect(pre_auth).to be_authorizable
      expect(pre_auth.client).to be(resolved_client)
    end

    it "ignores a preloaded client for another client_id" do
      other_client = Doorkeeper::OAuth::Client.new(FactoryBot.create(:application))
      expect(Doorkeeper::OAuth::Client).to receive(:find).with(client.uid).and_call_original

      pre_auth.preload_client(other_client)

      expect(pre_auth).to be_authorizable
      expect(pre_auth.client.uid).to eq(client.uid)
    end
  end

  context "when using default grant flows" do
    it 'accepts "code" as response type' do
      attributes[:response_type] = "code"
      expect(pre_auth).to be_authorizable
    end

    it 'accepts "token" as response type' do
      allow(server).to receive(:grant_flows).and_return(["implicit"])
      attributes[:response_type] = "token"
      expect(pre_auth).to be_authorizable
    end
  end

  context "when authorization code grant flow is disabled" do
    before do
      allow(server).to receive(:grant_flows).and_return(["implicit"])
    end

    it 'does not accept "code" as response type' do
      attributes[:response_type] = "code"
      expect(pre_auth).not_to be_authorizable
    end
  end

  context "when implicit grant flow is disabled" do
    before do
      allow(server).to receive(:grant_flows).and_return(["authorization_code"])
    end

    it 'does not accept "token" as response type' do
      attributes[:response_type] = "token"
      expect(pre_auth).not_to be_authorizable
    end
  end

  context "with response_mode parameter is provided" do
    context "when response_type is 'code'" do
      before { attributes[:response_type] = "code" }

      it "sets response_mode as 'query' when it is not provided" do
        attributes[:response_mode] = ""

        expect(pre_auth).to be_authorizable
        expect(pre_auth.response_mode).to eq("query")
      end

      it 'accepts "query" as response_mode' do
        attributes[:response_mode] = "query"
        expect(pre_auth).to be_authorizable
      end

      it 'accepts "fragment" as response_mode' do
        attributes[:response_mode] = "fragment"
        expect(pre_auth).to be_authorizable
      end

      it 'accepts "form_post" as response_mode' do
        attributes[:response_mode] = "form_post"
        expect(pre_auth).to be_authorizable
      end

      it "does not accept response_mode other than query, fragment, form_post" do
        attributes[:response_mode] = "other response_mode"

        expect(pre_auth).not_to be_authorizable
      end
    end

    context "when response_type is 'token'" do
      before do
        allow(server).to receive(:grant_flows).and_return(["implicit"])
        attributes[:response_type] = "token"
      end

      it "sets response_mode as 'fragment' when it is not provided" do
        attributes[:response_mode] = ""

        expect(pre_auth).to be_authorizable
        expect(pre_auth.response_mode).to eq("fragment")
      end

      it 'accepts "fragment" as response_mode' do
        attributes[:response_mode] = "fragment"
        expect(pre_auth).to be_authorizable
      end

      it 'accepts "form_post" as response_mode' do
        attributes[:response_mode] = "form_post"
        expect(pre_auth).to be_authorizable
      end

      it 'does not accept "query" response_mode when response_type is "token"' do
        attributes[:response_mode] = "query"

        expect(pre_auth).not_to be_authorizable
      end
    end
  end

  context "when client application does not restrict valid scopes" do
    it "accepts valid scopes" do
      attributes[:scope] = "public"
      expect(pre_auth).to be_authorizable
    end

    it "rejects (globally) non-valid scopes" do
      attributes[:scope] = "invalid"
      expect(pre_auth).not_to be_authorizable
    end

    it "rejects a non-string scope (e.g. scope[a]=b) with invalid_request rather than raising" do
      attributes[:scope] = { "a" => "b" }.with_indifferent_access

      expect { @authorizable = pre_auth.authorizable? }.not_to raise_error
      expect(@authorizable).to be false
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRequest)
      expect(pre_auth.invalid_request_reason).to eq(:unknown)
    end

    it "accepts scopes which are permitted for grant_type" do
      allow(server).to receive(:scopes_by_grant_type).and_return(authorization_code: [:public])
      attributes[:scope] = "public"
      expect(pre_auth).to be_authorizable
    end

    it "rejects scopes which are not permitted for grant_type" do
      allow(server).to receive(:scopes_by_grant_type).and_return(authorization_code: [:profile])
      attributes[:scope] = "public"
      expect(pre_auth).not_to be_authorizable
    end
  end

  context "when client application restricts valid scopes" do
    let(:application) do
      FactoryBot.create(:application, scopes: Doorkeeper::OAuth::Scopes.from_string("public nonsense"))
    end

    it "accepts valid scopes" do
      attributes[:scope] = "public"
      expect(pre_auth).to be_authorizable
    end

    it "rejects (globally) non-valid scopes" do
      attributes[:scope] = "invalid"
      expect(pre_auth).not_to be_authorizable
    end

    it "rejects (application level) non-valid scopes" do
      attributes[:scope] = "profile"
      expect(pre_auth).not_to be_authorizable
    end

    it "accepts scopes which are permitted for grant_type" do
      allow(server).to receive(:scopes_by_grant_type).and_return(authorization_code: [:public])
      attributes[:scope] = "public"
      expect(pre_auth).to be_authorizable
    end

    it "rejects scopes which are not permitted for grant_type" do
      allow(server).to receive(:scopes_by_grant_type).and_return(authorization_code: [:profile])
      attributes[:scope] = "public"
      expect(pre_auth).not_to be_authorizable
    end
  end

  context "when scope is not provided to pre_authorization" do
    before { attributes[:scope] = nil }

    context "when default scopes is provided" do
      it "uses default scopes" do
        allow(server).to receive(:default_scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("default_scope"))
        expect(pre_auth).to be_authorizable
        expect(pre_auth.scope).to eq("default_scope")
        expect(pre_auth.scopes).to eq(Doorkeeper::OAuth::Scopes.from_string("default_scope"))
      end
    end

    context "when default scopes is none" do
      it "not be authorizable when none default scope" do
        allow(server).to receive(:default_scopes).and_return(Doorkeeper::OAuth::Scopes.new)
        expect(pre_auth).not_to be_authorizable
      end
    end

    context "when dynamic scopes are enabled" do
      before do
        Doorkeeper.configure do
          enable_dynamic_scopes
        end
      end

      context "when the server default scope holds the pattern" do
        let(:application) do
          FactoryBot.create(:application, redirect_uri: "https://app.com/callback", scopes: "user:1")
        end

        it "grants the application scope matched by the pattern" do
          allow(server).to receive(:default_scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("user:*"))

          expect(pre_auth).to be_authorizable
          expect(pre_auth.scope).to eq("user:1")
        end
      end

      context "when the application scope holds the pattern" do
        let(:application) do
          FactoryBot.create(:application, redirect_uri: "https://app.com/callback", scopes: "user:*")
        end

        it "grants the default scope matched by the pattern" do
          allow(server).to receive(:default_scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("user:1"))

          expect(pre_auth).to be_authorizable
          expect(pre_auth.scope).to eq("user:1")
        end
      end
    end
  end

  it "matches the redirect uri against client's one" do
    attributes[:redirect_uri] = "http://nothesame.com"
    expect(pre_auth).not_to be_authorizable
  end

  it "stores the state" do
    expect(pre_auth.state).to eq("save-this")
  end

  it "rejects if response type is not allowed" do
    attributes[:response_type] = "whops"
    expect(pre_auth).not_to be_authorizable
  end

  it "requires an existing client" do
    attributes[:client_id] = nil
    expect(pre_auth).not_to be_authorizable
  end

  it "requires a redirect uri" do
    attributes[:redirect_uri] = nil
    expect(pre_auth).not_to be_authorizable
  end

  # A record that predates the script-scheme check, or was written around
  # the validator, must still be refused: with `response_mode=form_post` the
  # redirect URI becomes the action of a form served from this origin.
  context "when the registered redirect_uri has a script scheme" do
    let(:script_uri) { "javascript://app.com/callback" }

    before { application.update_column(:redirect_uri, script_uri) }

    it "is not authorizable even when the request matches it exactly" do
      attributes[:redirect_uri] = script_uri

      expect(pre_auth).not_to be_authorizable
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRedirectUri)
    end
  end

  context "when the application has no registered redirect_uri" do
    before do
      allow(Doorkeeper.config).to receive(:allow_blank_redirect_uri?).and_return(true)
    end

    let(:application) { FactoryBot.create(:application, redirect_uri: "") }

    # RFC 6749 §3.1.2.3: when no redirection URI has been registered, the
    # client MUST include one in the authorization request, and a provided
    # value must still match a registered URI — so an application registered
    # without a redirect_uri cannot use redirect-based flows at all.
    it "is not authorizable when the request omits the redirect_uri" do
      attributes[:redirect_uri] = nil

      expect(pre_auth).not_to be_authorizable
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRedirectUri)
    end

    it "is not authorizable when the request provides a redirect_uri" do
      attributes[:redirect_uri] = "https://app.com/callback"

      expect(pre_auth).not_to be_authorizable
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRedirectUri)
    end
  end

  context "when resource_owner cannot access client application" do
    before { allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false }) }

    it "is not authorizable" do
      expect(pre_auth).not_to be_authorizable
    end
  end

  describe "#client_valid?" do
    it "is valid for a registered client with a matching redirect_uri" do
      expect(pre_auth.client_valid?).to be(true)
      expect(pre_auth.error).to be_nil
    end

    it "is invalid with invalid_request when the client_id is missing" do
      attributes[:client_id] = nil

      expect(pre_auth.client_valid?).to be(false)
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRequest)
      expect(pre_auth.missing_param).to eq(:client_id)
    end

    it "is invalid with invalid_client when the client is not registered" do
      attributes[:client_id] = "unknown-client"

      expect(pre_auth.client_valid?).to be(false)
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidClient)
    end

    it "is invalid with invalid_redirect_uri when the redirect_uri does not match" do
      attributes[:redirect_uri] = "https://other.example/callback"

      expect(pre_auth.client_valid?).to be(false)
      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRedirectUri)
    end

    it "does not run validations that depend on the resource owner" do
      allow(Doorkeeper.configuration).to receive(:authorize_resource_owner_for_client).and_return(->(*_) { false })

      expect(pre_auth.client_valid?).to be(true)
    end

    it "does not validate the remaining request parameters" do
      attributes[:response_type] = "bogus"
      attributes[:scope] = "unknown"

      expect(pre_auth.client_valid?).to be(true)
      expect(pre_auth).not_to be_authorizable
    end
  end

  # resource_indicator_validator is configured but the generator that adds the
  # `resource` column was never run, so there is nowhere to record the audience
  # the client is asking for. Issuing the grant raised MissingResourceColumn
  # out of Authorization::Code, which the authorization endpoint does not
  # rescue.
  context "when a resource is requested but the resource column is missing" do
    let(:attributes) do
      {
        client_id: client.uid,
        response_type: "code",
        redirect_uri: "https://app.com/callback",
        resource: "https://api.example.com/",
      }
    end

    before do
      config_is_set(:resource_indicator_validator, ->(_indicators, _client) { true })
      allow(Doorkeeper.config.access_grant_model).to receive(:resource_indicators_supported?).and_return(false)
      allow(Doorkeeper.config.access_token_model).to receive(:resource_indicators_supported?).and_return(false)
    end

    it "is not authorizable" do
      expect(pre_auth).not_to be_authorizable
    end

    it "answers server_error rather than raising out of the endpoint" do
      pre_auth.authorizable?

      expect(pre_auth.error).to eq(Doorkeeper::Errors::ServerError)
    end

    it "still answers invalid_target when the requested resource is malformed" do
      pre_auth = described_class.new(server, attributes.merge(resource: "not-an-absolute-uri"))
      pre_auth.authorizable?

      expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidTarget)
    end

    it "authorizes a request that asks for no resource at all" do
      pre_auth = described_class.new(server, attributes.except(:resource))

      expect(pre_auth).to be_authorizable
    end
  end

  describe "as_json" do
    before { pre_auth.authorizable? }

    it { is_expected.to respond_to :as_json }

    shared_examples "returns the pre authorization" do
      it "returns the pre authorization" do
        expect(json[:client_id]).to eq client.uid
        expect(json[:redirect_uri]).to eq pre_auth.redirect_uri
        expect(json[:state]).to eq pre_auth.state
        expect(json[:response_type]).to eq pre_auth.response_type
        expect(json[:scope]).to eq pre_auth.scope
        expect(json[:client_name]).to eq client.name
        expect(json[:status]).to eq I18n.t("doorkeeper.pre_authorization.status")
      end
    end

    context "when called without params" do
      let(:json) { pre_auth.as_json }

      include_examples "returns the pre authorization"
    end

    context "when called with params" do
      let(:json) { pre_auth.as_json(foo: "bar") }

      include_examples "returns the pre authorization"
    end
  end

  describe "as_json with custom access token attributes" do
    before do
      allow(Doorkeeper.config).to receive(:custom_access_token_attributes).and_return([:tenant_name])
      attributes[:tenant_name] = "alpha"
    end

    it "includes the custom attributes in the pre authorization" do
      expect(pre_auth).to be_authorizable
      expect(pre_auth.as_json).to include(tenant_name: "alpha")
    end
  end

  describe "#form_post_response?" do
    it { is_expected.to respond_to(:form_post_response?) }

    it "return true when response_mode is form_post" do
      attributes[:response_mode] = "form_post"
      expect(pre_auth.form_post_response?).to be true
    end

    it "when response_mode is other than form_post" do
      attributes[:response_mode] = "fragment"
      expect(pre_auth.form_post_response?).to be false
    end
  end

  context "when using PKCE params" do
    context "when PKCE is supported" do
      before do
        allow(Doorkeeper::AccessGrant).to receive(:pkce_supported?).and_return(true)
      end

      it "accepts a blank code_challenge" do
        attributes[:code_challenge] = " "

        expect(pre_auth).to be_authorizable
      end

      it "accepts a code_challenge with a known code_challenge_method" do
        attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
        attributes[:code_challenge_method] = "plain"

        expect(pre_auth).to be_authorizable

        attributes[:code_challenge_method] = "S256"

        expect(pre_auth).to be_authorizable
      end

      it "rejects unknown values for code_challenge_method" do
        attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
        attributes[:code_challenge_method] = "unknown"

        expect(pre_auth).not_to be_authorizable
      end

      context "when pkce_code_challenge_methods is set to none" do
        before do
          Doorkeeper.configure do
            pkce_code_challenge_methods []
          end
        end

        it "rejects plain as a code_challenge_method" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error_response.description).to eq(
            "The authorization server does not support PKCE as there are no accepted code_challenge_method values.",
          )
        end
      end

      context "when pkce_code_challenge_methods is set to only S256" do
        before do
          Doorkeeper.configure do
            pkce_code_challenge_methods ["S256"]
          end
        end

        it "accepts S256 as a code_challenge_method" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "S256"

          expect(pre_auth).to be_authorizable
        end

        it "rejects plain as a code_challenge_method" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error_response.description).to eq("The code_challenge_method must be S256.")
        end
      end

      it "rejects unknown as a code_challenge_method" do
        attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
        attributes[:code_challenge_method] = "unknown"

        expect(pre_auth).not_to be_authorizable
        expect(pre_auth.error_response.description).to eq("The code_challenge_method must be one of plain, S256.")
      end
    end

    context "when PKCE is not supported" do
      before do
        allow(Doorkeeper::AccessGrant).to receive(:pkce_supported?).and_return(false)
      end

      it "accepts unknown values for code_challenge_method" do
        attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
        attributes[:code_challenge_method] = "unknown"

        expect(pre_auth).to be_authorizable
      end

      # force_pkce without the columns the doorkeeper:pkce generator adds: the
      # challenge cannot be stored, so the code would be exchangeable with any
      # code_verifier.
      context "when force_pkce is enabled" do
        before do
          allow(Doorkeeper.config).to receive(:force_pkce?).and_return(true)
          allow(Rails.logger).to receive(:error)
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"
        end

        it "answers server_error instead of issuing a code that cannot be bound" do
          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error).to eq(Doorkeeper::Errors::ServerError)
        end

        it "logs the generator to run" do
          expect(Rails.logger).to receive(:error).with(/rails generate doorkeeper:pkce/)

          pre_auth.authorizable?
        end

        it "still answers invalid_request when the code_challenge is missing" do
          attributes.delete(:code_challenge)

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error).to eq(Doorkeeper::Errors::InvalidRequest)
        end

        # Without the columns no code_challenge_method is supported, so there
        # is nothing to tell an unknown method apart from a known one.
        it "answers server_error for an unknown code_challenge_method too" do
          attributes[:code_challenge_method] = "unknown"

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error).to eq(Doorkeeper::Errors::ServerError)
        end

        it "authorizes a response type that issues no code" do
          allow(server).to receive(:grant_flows).and_return(%w[implicit])
          attributes[:response_type] = "token"
          attributes.delete(:code_challenge)
          attributes.delete(:code_challenge_method)

          expect(pre_auth).to be_authorizable
        end
      end
    end

    context "when force_pkce is enabled" do
      before do
        allow_any_instance_of(Doorkeeper::Config).to receive(:force_pkce?).and_return(true)
      end

      context "when the app is confidential" do
        before do
          application.update(confidential: true)
        end

        it "does not accept a blank code_challenge" do
          attributes[:code_challenge] = " "

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error_response.description).to eq(translated_invalid_request_error_message(:invalid_code_challenge, nil))
        end

        it "accepts a code challenge" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).to be_authorizable
        end
      end

      context "when the app is not confidential" do
        before do
          application.update(confidential: false)
        end

        it "does not accept a blank code_challenge" do
          attributes[:code_challenge] = " "

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error_response.description).to eq(translated_invalid_request_error_message(:invalid_code_challenge, nil))
        end

        it "accepts a code challenge" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).to be_authorizable
        end
      end

      # PKCE protects the authorization code exchange (RFC 7636), so response
      # types that never issue a code have no token-endpoint step where a
      # code_verifier could be checked — a challenge must not be required.
      context "when the response type does not issue an authorization code" do
        before do
          allow(server).to receive(:grant_flows).and_return(%w[implicit])
          attributes[:response_type] = "token"
        end

        it "accepts the request without a code_challenge" do
          attributes.delete(:code_challenge)

          expect(pre_auth).to be_authorizable
        end

        it "accepts the request with a code_challenge" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).to be_authorizable
        end
      end

      context "when an extension-registered response type issues no code" do
        around do |example|
          origin_flows = Doorkeeper::GrantFlow::Registry.flows.dup
          example.run
          Doorkeeper::GrantFlow::Registry.flows = origin_flows
        end

        before do
          Doorkeeper::GrantFlow.register(
            :id_token_token,
            response_type_matches: "id_token token",
            response_mode_matches: %w[fragment form_post],
            response_type_strategy: Doorkeeper::Request::Token,
          )
          allow(server).to receive(:grant_flows).and_return(%w[id_token_token])
          attributes[:response_type] = "id_token token"
        end

        it "accepts the request without a code_challenge" do
          attributes.delete(:code_challenge)

          expect(pre_auth).to be_authorizable
        end

        it "accepts the request with a code_challenge" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).to be_authorizable
        end
      end

      context "when an extension-registered hybrid response type issues a code" do
        around do |example|
          origin_flows = Doorkeeper::GrantFlow::Registry.flows.dup
          example.run
          Doorkeeper::GrantFlow::Registry.flows = origin_flows
        end

        before do
          Doorkeeper::GrantFlow.register(
            :hybrid,
            response_type_matches: "code id_token",
            response_mode_matches: %w[fragment form_post],
            response_type_strategy: Doorkeeper::Request::Code,
          )
          allow(server).to receive(:grant_flows).and_return(%w[hybrid])
          attributes[:response_type] = "code id_token"
        end

        it "does not accept the request without a code_challenge" do
          attributes.delete(:code_challenge)

          expect(pre_auth).not_to be_authorizable
          expect(pre_auth.error_response.description).to eq(translated_invalid_request_error_message(:invalid_code_challenge, nil))
        end

        it "accepts a code challenge" do
          attributes[:code_challenge] = "a45a9fea-0676-477e-95b1-a40f72ac3cfb"
          attributes[:code_challenge_method] = "plain"

          expect(pre_auth).to be_authorizable
        end
      end
    end
  end
end
