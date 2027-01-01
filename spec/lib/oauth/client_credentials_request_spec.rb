# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::ClientCredentialsRequest do
  subject(:request) { described_class.new(server, client) }

  let(:server) do
    double(
      default_scopes: nil,
      access_token_expires_in: 2.hours,
      public_client_access_token_expires_in: nil,
      custom_access_token_expires_in: ->(_context) { nil },
    )
  end

  let(:application)   { FactoryBot.create(:application, scopes: "") }
  let(:client)        { double :client, application: application, scopes: "" }
  let(:token_creator) { double :issuer, create: true, token: double }

  before do
    allow(server).to receive(:option_defined?).with(:custom_access_token_expires_in).and_return(true)
    allow(request).to receive(:issuer).and_return(token_creator)
  end

  it "returns :grant_type as client_credentials" do
    expect(request.grant_type).to eq(Doorkeeper::OAuth::CLIENT_CREDENTIALS)
  end

  it "issues an access token for the current client" do
    expect(token_creator).to receive(:create).with(client, nil, {})
    request.authorize
  end

  it "has successful response when issue was created" do
    request.authorize
    expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
  end

  context "when issue was not created" do
    before do
      issuer = double create: false, error: Doorkeeper::Errors::UnsupportedResponseType
      allow(request).to receive(:issuer).and_return(issuer)
    end

    it "has an error response" do
      request.authorize
      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
    end

    it "delegates the error to issuer" do
      request.authorize
      expect(request.error).to eq(Doorkeeper::Errors::UnsupportedResponseType)
    end
  end

  context "with scopes" do
    let(:default_scopes) { Doorkeeper::OAuth::Scopes.from_string("public email") }

    before do
      allow(server).to receive(:default_scopes).and_return(default_scopes)
    end

    it "issues an access token with default scopes if none was requested" do
      expect(token_creator).to receive(:create).with(client, default_scopes, {})
      request.authorize
    end

    it "issues an access token with requested scopes" do
      request = described_class.new(server, client, scope: "email")
      allow(request).to receive(:issuer).and_return(token_creator)
      expect(token_creator).to receive(:create).with(client, Doorkeeper::OAuth::Scopes.from_string("email"), {})
      request.authorize
    end
  end

  context "with custom_access_token_attributes configured" do
    before do
      Doorkeeper.configure do
        custom_access_token_attributes [:tenant_id]
      end
    end

    it "issues an access token with the custom access token attributes" do
      request = described_class.new(server, client, scope: "email", tenant_id: 9000)
      allow(request).to receive(:issuer).and_return(token_creator)
      expect(token_creator).to receive(:create).with(client, Doorkeeper::OAuth::Scopes.from_string("email"), { tenant_id: 9000 })
      request.authorize
    end
  end

  context "with restricted client" do
    let(:default_scopes) do
      Doorkeeper::OAuth::Scopes.from_string("public email")
    end
    let(:server_scopes) do
      Doorkeeper::OAuth::Scopes.from_string("public email phone")
    end
    let(:client_scopes) do
      Doorkeeper::OAuth::Scopes.from_string("public phone")
    end

    before do
      allow(server).to receive_messages(default_scopes: default_scopes, scopes: server_scopes, access_token_expires_in: 100)
      allow(application).to receive(:scopes).and_return(client_scopes)
      allow(client).to receive(:id).and_return(nil)
    end

    it "delegates the error to issuer if no scope was requested" do
      request = described_class.new(server, client)
      request.authorize
      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
      expect(request.error).to eq(Doorkeeper::Errors::InvalidScope)
    end

    it "issues an access token with requested scopes" do
      request = described_class.new(server, client, scope: "phone")
      request.authorize
      expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
      expect(request.response.token.scopes_string).to eq("phone")
    end
  end

  context "when the client is an application record rather than an OAuth::Client" do
    let(:application) { FactoryBot.create(:application, scopes: "public phone") }
    let(:server_scopes) { Doorkeeper::OAuth::Scopes.from_string("public email phone") }

    before do
      allow(server).to receive_messages(scopes: server_scopes, access_token_expires_in: 100)
    end

    it "issues an access token with the requested application scope" do
      request = described_class.new(server, application, scope: "phone")

      expect do
        request.authorize
      end.to change { application.reload.access_tokens.count }.by(1)

      expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
      expect(request.response.token.scopes_string).to eq("phone")
    end

    it "rejects scopes not permitted by the application" do
      request = described_class.new(server, application, scope: "email")

      expect do
        request.authorize
      end.not_to(change { Doorkeeper::AccessToken.count })

      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
      expect(request.error).to eq(Doorkeeper::Errors::InvalidScope)
    end

    it "passes the application to allow_grant_flow_for_client" do
      received = nil
      config_is_set(
        :allow_grant_flow_for_client,
        lambda { |_grant_flow, app|
          received = app
          false
        },
      )

      request = described_class.new(server, application, scope: "phone")
      request.authorize

      expect(received).to eq(application)
      expect(request.error).to eq(Doorkeeper::Errors::UnauthorizedClient)
    end

    it "passes an OAuth::Client wrapper to resource_indicator_validator" do
      received_clients = []
      config_is_set(
        :resource_indicator_validator,
        lambda { |_indicators, oauth_client|
          received_clients << oauth_client
          oauth_client.application.present?
        },
      )

      request = described_class.new(
        server,
        application,
        scope: "phone",
        resource: ["https://api.example.com/"],
      )
      request.authorize

      expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
      expect(received_clients).to contain_exactly(an_instance_of(Doorkeeper::OAuth::Client))
      expect(received_clients.first.application).to eq(application)
    end

    it "keeps the application as context.client and preserves TTL when the model responds to #client" do
      application.define_singleton_method(:client) { Object.new }
      contexts = []
      allow(server).to receive_messages(
        access_token_expires_in: 7200,
        public_client_access_token_expires_in: 600,
        custom_access_token_expires_in: lambda { |context|
          contexts << context
          nil
        },
      )

      request = described_class.new(server, application, scope: "phone")
      request.authorize

      expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
      expect(contexts.first.client).to eq(application)
      expect(request.response.token.expires_in).to eq(7200)
    end
  end

  context "when the client is an OAuth::Client wrapping nil" do
    let(:nil_client) { Doorkeeper::OAuth::Client.new(nil) }
    let(:server_scopes) { Doorkeeper::OAuth::Scopes.from_string("public") }

    before do
      config_is_set(:allow_client_credentials_grant_for_public_clients, true)
      allow(server).to receive_messages(
        default_scopes: server_scopes,
        scopes: server_scopes,
        access_token_expires_in: 100,
      )
    end

    it "rejects with invalid_client instead of issuing an orphaned token" do
      request = described_class.new(server, nil_client, scope: "public")

      expect do
        request.authorize
      end.not_to(change { Doorkeeper::AccessToken.count })

      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
      expect(request.error).to eq(Doorkeeper::Errors::InvalidClient)
    end

    it "rejects with invalid_client without raising when scope is omitted" do
      request = described_class.new(server, nil_client)

      expect do
        request.authorize
      end.not_to(change { Doorkeeper::AccessToken.count })

      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
      expect(request.error).to eq(Doorkeeper::Errors::InvalidClient)
    end

    it "rejects with invalid_client without raising when reuse_access_token and allow_grant_flow_for_client are set" do
      config_is_set(:reuse_access_token, true)
      config_is_set(:allow_grant_flow_for_client, ->(_grant_flow, app) { app.uid.present? })

      request = described_class.new(server, nil_client, scope: "public")

      expect do
        request.authorize
      end.not_to(change { Doorkeeper::AccessToken.count })

      expect(request.response).to be_a(Doorkeeper::OAuth::ErrorResponse)
      expect(request.error).to eq(Doorkeeper::Errors::InvalidClient)
    end
  end
end
