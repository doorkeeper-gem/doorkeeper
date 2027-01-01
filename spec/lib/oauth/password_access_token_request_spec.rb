# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::PasswordAccessTokenRequest do
  subject(:request) do
    described_class.new(server, client, credentials, owner)
  end

  let(:server) do
    double(
      :server,
      default_scopes: Doorkeeper::OAuth::Scopes.new,
      access_token_expires_in: 2.hours,
      refresh_token_enabled?: false,
      custom_access_token_expires_in: lambda { |context|
        context.grant_type == Doorkeeper::OAuth::PASSWORD ? 1234 : nil
      },
    )
  end
  let(:client) { Doorkeeper::OAuth::Client.new(FactoryBot.create(:application)) }
  let(:credentials) { Doorkeeper::OAuth::Client::Credentials.new("uid", "secret") }
  let(:application) { client.application }
  let(:owner) { FactoryBot.build_stubbed(:resource_owner) }

  before do
    allow(server).to receive(:option_defined?).with(:custom_access_token_expires_in).and_return(true)
  end

  it "issues a new token for the client" do
    expect do
      request.authorize
    end.to change { application.reload.access_tokens.count }.by(1)

    expect(application.reload.access_tokens.max_by(&:created_at).expires_in).to eq(1234)
  end

  context "when authorize_resource_owner_for_client denies the resource owner" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        authorize_resource_owner_for_client { |_client, _owner| false }
      end
    end

    it "refuses with invalid_grant and issues no token" do
      expect { request.authorize }.not_to(change { Doorkeeper::AccessToken.count })
      expect(request.error).to eq(Doorkeeper::Errors::InvalidGrant)
    end
  end

  it "doesn't issue a new token without client authentication" do
    request = described_class.new(server, nil, nil, owner)
    expect do
      request.authorize
    end.not_to(change { Doorkeeper::AccessToken.count })

    expect(request.error).to eq(Doorkeeper::Errors::InvalidClient)
  end

  context "when skip_client_authentication_for_password_grant is true" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        skip_client_authentication_for_password_grant true
      end
    end

    it "issues a new token for the client without client authentication" do
      request = described_class.new(server, nil, nil, owner)
      expect do
        request.authorize
      end.to change { Doorkeeper::AccessToken.count }.by(1)

      expect(Doorkeeper::AccessToken.all.max_by(&:created_at).expires_in).to eq(1234)
    end
  end

  it "doesn't issue a new token with an invalid client" do
    request = described_class.new(server, nil, credentials, owner, { client_id: "bad_id" })
    expect do
      request.authorize
    end.not_to(change { Doorkeeper::AccessToken.count })

    expect(request.error).to eq(Doorkeeper::Errors::InvalidClient)
  end

  it "requires the owner" do
    request = described_class.new(server, client, credentials, nil)
    request.validate
    expect(request.error).to eq(Doorkeeper::Errors::InvalidGrant)
  end

  it "creates token even when there is already one (default)" do
    FactoryBot.create(
      :access_token,
      application_id: client.id,
      resource_owner_id: owner.id,
      resource_owner_type: owner.class.name,
    )

    expect do
      request.authorize
    end.to change { Doorkeeper::AccessToken.count }.by(1)
  end

  it "skips token creation if there is already one reusable" do
    allow(Doorkeeper.configuration).to receive(:reuse_access_token).and_return(true)
    FactoryBot.create(
      :access_token,
      application_id: client.id,
      resource_owner_id: owner.id,
      resource_owner_type: owner.class.name,
    )

    expect do
      request.authorize
    end.not_to(change { Doorkeeper::AccessToken.count })
  end

  it "creates token when there is already one but non reusable" do
    allow(Doorkeeper.configuration).to receive(:reuse_access_token).and_return(true)
    FactoryBot.create(
      :access_token,
      application_id: client.id,
      resource_owner_id: owner.id,
      resource_owner_type: owner.class.name,
    )
    allow_any_instance_of(Doorkeeper::AccessToken).to receive(:reusable?).and_return(false)

    expect do
      request.authorize
    end.to change { Doorkeeper::AccessToken.count }.by(1)
  end

  it "calls configured request callback methods" do
    expect(Doorkeeper.configuration.before_successful_strategy_response)
      .to receive(:call).with(request).once

    expect(Doorkeeper.configuration.after_successful_strategy_response)
      .to receive(:call).with(request, instance_of(Doorkeeper::OAuth::TokenResponse)).once

    request.authorize
  end

  describe "with scopes" do
    subject(:request) do
      described_class.new(server, client, credentials, owner, scope: "public")
    end

    context "when scopes_by_grant_type is not configured for grant_type" do
      it "returns error when scopes are invalid" do
        allow(server).to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("another"))
        request.validate
        expect(request.error).to eq(Doorkeeper::Errors::InvalidScope)
      end

      it "creates the token with scopes if scopes are valid" do
        allow(server).to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("public"))
        expect do
          request.authorize
        end.to change { Doorkeeper::AccessToken.count }.by(1)

        expect(Doorkeeper::AccessToken.last.scopes).to include("public")
      end
    end

    context "when scopes_by_grant_type is configured for grant_type" do
      it "returns error when scopes are valid but not permitted for grant_type" do
        allow(server)
          .to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("public"))
        allow(Doorkeeper.configuration)
          .to receive(:scopes_by_grant_type).and_return(password: "another")
        request.validate
        expect(request.error).to eq(Doorkeeper::Errors::InvalidScope)
      end

      it "creates the token with scopes if scopes are valid and permitted for grant_type" do
        allow(server).to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("public"))
        allow(Doorkeeper.configuration)
          .to receive(:scopes_by_grant_type).and_return(password: [:public])

        expect do
          request.authorize
        end.to change { Doorkeeper::AccessToken.count }.by(1)

        expect(Doorkeeper::AccessToken.last.scopes).to include("public")
      end
    end
  end

  describe "with custom expiry" do
    let(:server) do
      double(
        :server,
        default_scopes: Doorkeeper::OAuth::Scopes.new,
        access_token_expires_in: 2.hours,
        refresh_token_enabled?: false,
        custom_access_token_expires_in: lambda { |context|
          if context.scopes.exists?("public")
            222
          elsif context.scopes.exists?("magic")
            Float::INFINITY
          end
        },
      )
    end

    before do
      allow(server).to receive(:option_defined?).with(:custom_access_token_expires_in).and_return(true)
    end

    it "checks scopes" do
      request = described_class.new(server, client, credentials, owner, scope: "public")
      allow(server).to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("public"))

      expect do
        request.authorize
      end.to change { Doorkeeper::AccessToken.count }.by(1)

      expect(Doorkeeper::AccessToken.last.expires_in).to eq(222)
    end

    it "falls back to the default otherwise" do
      request = described_class.new(server, client, credentials, owner, scope: "private")
      allow(server).to receive(:scopes).and_return(Doorkeeper::OAuth::Scopes.from_string("private"))

      expect do
        request.authorize
      end.to change { Doorkeeper::AccessToken.count }.by(1)

      expect(Doorkeeper::AccessToken.last.expires_in).to eq(2.hours)
    end
  end
end
