# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::ClientCredentials::Creator do
  subject(:creator) { described_class.new }

  let(:client) { FactoryBot.create :application }
  let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public") }

  before do
    default_scopes_exist :public
  end

  it "creates a new token" do
    expect do
      creator.call(client, scopes)
    end.to change { Doorkeeper::AccessToken.count }.by(1)
  end

  it "resolves the application from an authenticated client wrapper" do
    oauth_client = Doorkeeper::OAuth::Client.new(client)

    expect do
      creator.call(oauth_client, scopes)
    end.to change { Doorkeeper::AccessToken.count }.by(1)

    expect(Doorkeeper::AccessToken.last.application).to eq(client)
  end

  # Doorkeeper never reaches the creator without a client of its own, but the
  # creator is a public, replaceable component: a host application calling it
  # with no client gets an application-less token rather than a NoMethodError.
  it "creates a token without an application when there is no client" do
    expect do
      creator.call(nil, scopes)
    end.to change { Doorkeeper::AccessToken.count }.by(1)

    expect(Doorkeeper::AccessToken.last.application).to be_nil
  end

  context "when reuse_access_token is true" do
    before do
      allow(Doorkeeper.config).to receive(:reuse_access_token).and_return(true)
    end

    context "when expiration is disabled" do
      it "returns the existing valid token" do
        existing_token = creator.call(client, scopes)

        result = creator.call(client, scopes)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end
    end

    context "when existing token has not crossed token_reuse_limit" do
      let!(:existing_token) { creator.call(client, scopes, expires_in: 1000) }

      before do
        allow(Doorkeeper.config).to receive(:token_reuse_limit).and_return(50)
        allow_any_instance_of(Doorkeeper::AccessToken).to receive(:expires_in_seconds).and_return(600)
      end

      it "returns the existing valid token" do
        result = creator.call(client, scopes, expires_in: 1000)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end

      context "when revoke_previous_client_credentials_token is false" do
        before do
          allow(Doorkeeper.config).to receive(:revoke_previous_client_credentials_token).and_return(false)
        end

        it "does not revoke the existing valid token" do
          creator.call(client, scopes, expires_in: 1000)
          expect(existing_token.reload).not_to be_revoked
        end
      end
    end

    context "when existing token has crossed token_reuse_limit" do
      it "returns a new token" do
        allow(Doorkeeper.config).to receive(:token_reuse_limit).and_return(50)
        existing_token = creator.call(client, scopes, expires_in: 1000)

        allow_any_instance_of(Doorkeeper::AccessToken).to receive(:expires_in_seconds).and_return(400)
        result = creator.call(client, scopes, expires_in: 1000)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
      end
    end

    context "when existing token has been expired" do
      it "returns a new token" do
        allow(Doorkeeper.configuration).to receive(:token_reuse_limit).and_return(50)
        existing_token = creator.call(client, scopes, expires_in: 1000)

        allow_any_instance_of(Doorkeeper::AccessToken).to receive(:expired?).and_return(true)
        result = creator.call(client, scopes, expires_in: 1000)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
      end
    end

    context "when custom access token attributes are used" do
      before do
        allow(Doorkeeper.config).to receive(:custom_access_token_attributes).and_return([:tenant_name])
      end

      it "does not return an existing token with custom attributes when the request has none" do
        existing_token = creator.call(client, scopes, tenant_name: "Me")

        result = creator.call(client, scopes)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
        expect(result.custom_attributes[:tenant_name]).to be_nil
      end

      it "returns an existing token when the custom attributes match" do
        existing_token = creator.call(client, scopes, tenant_name: "Me")

        result = creator.call(client, scopes, tenant_name: "Me")

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end

      it "returns an existing token without custom attributes when the request has none" do
        existing_token = creator.call(client, scopes)

        result = creator.call(client, scopes)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end
    end

    context "when public_client_access_token_expires_in is configured" do
      before do
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        client.update!(confidential: false)
      end

      it "does not return a never-expiring token to a public client" do
        existing_token = creator.call(client, scopes)

        result = creator.call(client, scopes, expires_in: 10.minutes)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
        expect(result.expires_in).to eq(600)
      end

      it "does not return a token that outlives the cap to a public client passed as an OAuth client" do
        existing_token = creator.call(client, scopes, expires_in: 1.day)

        result = creator.call(Doorkeeper::OAuth::Client.new(client), scopes, expires_in: 10.minutes)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
      end

      # The issuer passes the OAuth client, which does not answer
      # #confidential? itself: the check has to look at its application.
      it "returns a long-lived token to a confidential client passed as an OAuth client" do
        client.update!(confidential: true)
        oauth_client = Doorkeeper::OAuth::Client.new(client)
        existing_token = creator.call(oauth_client, scopes, expires_in: 1.day)

        result = creator.call(oauth_client, scopes, expires_in: 1.day)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end

      it "returns an existing token that fits under the cap" do
        existing_token = creator.call(client, scopes, expires_in: 10.minutes)

        result = creator.call(client, scopes, expires_in: 10.minutes)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end

      it "returns a never-expiring token to a confidential client" do
        client.update!(confidential: true)
        existing_token = creator.call(client, scopes)

        result = creator.call(client, scopes)

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end
    end

    context "when the request is DPoP-bound" do
      it "returns a token bound to the same key" do
        existing_token = creator.call(client, scopes, dpop_jkt: "jkt_abc")

        result = creator.call(client, scopes, dpop_jkt: "jkt_abc")

        expect(Doorkeeper::AccessToken.count).to eq(1)
        expect(result).to eq(existing_token)
      end

      it "does not return a token bound to a different key" do
        existing_token = creator.call(client, scopes, dpop_jkt: "jkt_abc")

        result = creator.call(client, scopes, dpop_jkt: "jkt_xyz")

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
        expect(result.dpop_jkt).to eq("jkt_xyz")
      end

      it "does not return a bound token when the request presents no proof" do
        existing_token = creator.call(client, scopes, dpop_jkt: "jkt_abc")

        result = creator.call(client, scopes)

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
        expect(result.dpop_jkt).to be_nil
      end

      it "does not return an unbound token when the request presents a proof" do
        existing_token = creator.call(client, scopes)

        result = creator.call(client, scopes, dpop_jkt: "jkt_abc")

        expect(Doorkeeper::AccessToken.count).to eq(2)
        expect(result).not_to eq(existing_token)
        expect(result.dpop_jkt).to eq("jkt_abc")
      end
    end
  end

  context "when reuse_access_token is false" do
    before do
      allow(Doorkeeper.config).to receive(:reuse_access_token).and_return(false)
    end

    it "returns a new token" do
      existing_token = creator.call(client, scopes)

      result = creator.call(client, scopes)

      expect(Doorkeeper::AccessToken.count).to eq(2)
      expect(result).not_to eq(existing_token)
    end
  end

  context "when revoke_previous_client_credentials_token is true" do
    let!(:existing_token) { creator.call(client, scopes, expires_in: 1000) }

    before do
      allow(Doorkeeper.configuration).to receive(:revoke_previous_client_credentials_token?).and_return(true)
    end

    it "revokes the existing token" do
      creator.call(client, scopes, expires_in: 1000)
      expect(existing_token.reload).to be_revoked
    end
  end

  context "when revoke_previous_client_credentials_token is false" do
    let!(:existing_token) { creator.call(client, scopes, expires_in: 1000) }

    before do
      allow(Doorkeeper.configuration).to receive(:revoke_previous_client_credentials_token?).and_return(false)
    end

    it "does not revoke the existing token" do
      creator.call(client, scopes, expires_in: 1000)
      expect(existing_token.reload).not_to be_revoked
    end
  end
end
