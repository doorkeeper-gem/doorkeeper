# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::ClientCredentialsRequest do
  subject(:request) do
    described_class.new(server, client).tap { |request| request.dpop_proof = dpop_proof }
  end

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
  let(:token_creator) { double :issuer, create: true, error: nil, token: double }
  let(:dpop_proof)    { nil }

  before do
    allow(server).to receive(:option_defined?).with(:custom_access_token_expires_in).and_return(true)
    allow(request).to receive(:issuer).and_return(token_creator)
  end

  it "returns :grant_type as client_credentials" do
    expect(request.grant_type).to eq(Doorkeeper::OAuth::CLIENT_CREDENTIALS)
  end

  it "issues an access token for the current client" do
    expect(token_creator).to receive(:create).with(client, nil, { dpop_jkt: nil })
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
      expect(token_creator).to receive(:create).with(client, default_scopes, { dpop_jkt: nil })
      request.authorize
    end

    it "issues an access token with requested scopes" do
      request = described_class.new(server, client, { scope: "email" })
      allow(request).to receive(:issuer).and_return(token_creator)
      expect(token_creator).to receive(:create).with(client, Doorkeeper::OAuth::Scopes.from_string("email"), { dpop_jkt: nil })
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
      request = described_class.new(server, client, { scope: "email", tenant_id: 9000 })
      allow(request).to receive(:issuer).and_return(token_creator)
      expect(token_creator).to receive(:create).with(client, Doorkeeper::OAuth::Scopes.from_string("email"), { tenant_id: 9000, dpop_jkt: nil })
      request.authorize
    end
  end

  it "does not validate resource indicators without a client" do
    config_is_set(:resource_indicator_validator, ->(*) { false })

    expect(described_class.new(server, nil).send(:validate_resource_indicators)).to be(true)
  end

  context "when a custom_access_token_attribute collides with the dpop thumbprint" do
    before do
      Doorkeeper.configure do
        custom_access_token_attributes [:dpop_jkt]
      end
    end

    it "does not let the custom_access_token_attribute override the dpop_jkt" do
      request = described_class.new(server, client, { dpop_jkt: "jkt_if_successful_override" })
      request.dpop_proof = dpop_proof_double
      allow(request).to receive(:issuer).and_return(token_creator)

      expect(token_creator).to receive(:create).with(client, nil, { dpop_jkt: "jkt_123" })
      request.authorize
    end

    it "does not let the custom_access_token_attribute bind the token without a dpop proof" do
      request = described_class.new(server, client, { dpop_jkt: "jkt_if_successful_override" })
      allow(request).to receive(:issuer).and_return(token_creator)

      expect(token_creator).to receive(:create).with(client, nil, { dpop_jkt: nil })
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
      request = described_class.new(server, client, { scope: "phone" })
      request.authorize
      expect(request.response).to be_a(Doorkeeper::OAuth::TokenResponse)
      expect(request.response.token.scopes_string).to eq("phone")
    end
  end

  include_examples(
    "sender-constraining access_token using dpop",
    when_bearer_token_expected: -> { expect(token_creator).to receive(:create).with(client, nil, {}) },
    when_dpop_token_expected: -> { expect(token_creator).to receive(:create).with(client, nil, { dpop_jkt: "jkt_123" }) },
  )
end
