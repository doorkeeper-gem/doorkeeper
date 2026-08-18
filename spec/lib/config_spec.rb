# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::Config do
  subject(:config) { Doorkeeper.config }

  describe "resource_owner_authenticator" do
    it "sets the block that is accessible via authenticate_resource_owner" do
      block = proc {}
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        resource_owner_authenticator(&block)
      end

      expect(config.authenticate_resource_owner).to eq(block)
    end

    it "prints warning message by default" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      expect(Rails.logger).to receive(:warn).with(
        I18n.t("doorkeeper.errors.messages.resource_owner_authenticator_not_configured"),
      )
      config.authenticate_resource_owner.call(nil)
    end
  end

  describe "resource_owner_from_credentials" do
    it "sets the block that is accessible via authenticate_resource_owner" do
      block = proc {}
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        resource_owner_from_credentials(&block)
      end

      expect(config.resource_owner_from_credentials).to eq(block)
    end

    it "prints warning message by default" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      expect(Rails.logger).to receive(:warn).with(
        I18n.t("doorkeeper.errors.messages.credential_flow_not_configured"),
      )
      config.resource_owner_from_credentials.call(nil)
    end
  end

  describe "setup_orm" do
    it "adds specific error message to NameError exception" do
      expect do
        Doorkeeper.configure { orm "hibernate" }
        Doorkeeper.setup
      end.to raise_error(NameError, /ORM adapter not found \(hibernate\)/)
    end

    it "does not change other exceptions" do
      allow(Doorkeeper).to receive(:setup_orm_adapter) { raise NoMethodError }

      expect do
        Doorkeeper.configure { orm "hibernate" }
        Doorkeeper.setup
      end.to raise_error(NoMethodError)
    end
  end

  describe "admin_authenticator" do
    it "sets the block that is accessible via authenticate_admin" do
      default_behaviour = "default behaviour"
      allow(described_class).to receive(:head).and_return(default_behaviour)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      expect(config.authenticate_admin.call({})).to eq(default_behaviour)
    end

    it "could be customized with a block" do
      block = proc {}
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        admin_authenticator(&block)
      end

      expect(config.authenticate_admin).to eq(block)
    end
  end

  describe "access_token_expires_in" do
    it "has 2 hours by default" do
      expect(config.access_token_expires_in).to eq(2.hours)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_expires_in 4.hours
      end
      expect(config.access_token_expires_in).to eq(4.hours)
    end

    it "can be set to nil" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_expires_in nil
      end

      expect(config.access_token_expires_in).to be_nil
    end
  end

  describe "public_client_access_token_expires_in" do
    it "is nil by default" do
      expect(config.public_client_access_token_expires_in).to be_nil
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        public_client_access_token_expires_in 1.hour
      end

      expect(config.public_client_access_token_expires_in).to eq(1.hour)
    end
  end

  describe "allow_client_credentials_grant_for_public_clients" do
    it "is false by default" do
      expect(config.allow_client_credentials_grant_for_public_clients).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        allow_client_credentials_grant_for_public_clients true
      end

      expect(config.allow_client_credentials_grant_for_public_clients).to be(true)
    end
  end

  describe "#allow_grant_flow_for_client?" do
    let(:confidential_client) { FactoryBot.build(:application, confidential: true) }
    let(:public_client) { FactoryBot.build(:application, confidential: false) }

    # RFC 6749 Section 4.4: "The client credentials grant type MUST only be
    # used by confidential clients."
    context "with the client credentials grant" do
      let(:grant_flow) { Doorkeeper::OAuth::CLIENT_CREDENTIALS }

      it "allows a confidential client" do
        expect(config.allow_grant_flow_for_client?(grant_flow, confidential_client)).to be(true)
      end

      it "refuses a public client" do
        expect(config.allow_grant_flow_for_client?(grant_flow, public_client)).to be(false)
      end

      it "refuses a missing client" do
        expect(config.allow_grant_flow_for_client?(grant_flow, nil)).to be(false)
      end

      it "refuses a client that does not say whether it is confidential" do
        expect(config.allow_grant_flow_for_client?(grant_flow, Object.new)).to be(false)
      end

      it "does not hand a public client to the allow_grant_flow_for_client block" do
        asked = []
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          allow_grant_flow_for_client { |flow, client| asked << [flow, client] }
        end

        expect(config.allow_grant_flow_for_client?(grant_flow, public_client)).to be(false)
        expect(asked).to be_empty
      end

      it "hands a confidential client to the allow_grant_flow_for_client block" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          allow_grant_flow_for_client { |_flow, client| client.name == "admin" }
        end

        expect(config.allow_grant_flow_for_client?(grant_flow, confidential_client)).to be(false)

        confidential_client.name = "admin"

        expect(config.allow_grant_flow_for_client?(grant_flow, confidential_client)).to be(true)
      end

      context "with allow_client_credentials_grant_for_public_clients" do
        it "allows a public client" do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            allow_client_credentials_grant_for_public_clients true
          end

          expect(config.allow_grant_flow_for_client?(grant_flow, public_client)).to be(true)
        end

        it "leaves a public client to the allow_grant_flow_for_client block" do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            allow_client_credentials_grant_for_public_clients true
            allow_grant_flow_for_client { |_flow, client| client.confidential? }
          end

          expect(config.allow_grant_flow_for_client?(grant_flow, public_client)).to be(false)
          expect(config.allow_grant_flow_for_client?(grant_flow, confidential_client)).to be(true)
        end
      end
    end

    it "allows a public client the other grant flows" do
      flows = [Doorkeeper::OAuth::AUTHORIZATION_CODE, Doorkeeper::OAuth::PASSWORD, Doorkeeper::OAuth::REFRESH_TOKEN]

      expect(flows.map { |flow| config.allow_grant_flow_for_client?(flow, public_client) }).to all(be(true))
    end
  end

  describe "require_resource_indicator" do
    it "is false by default" do
      expect(config.require_resource_indicator).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        resource_indicator_validator ->(_indicators, _client) { true }
        require_resource_indicator true
      end

      expect(config.require_resource_indicator).to be(true)
    end

    it "warns when resource_indicator_validator is not set" do
      expect(Rails.logger).to receive(:warn).with(/require_resource_indicator is set, but resource_indicator_validator/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        require_resource_indicator true
      end
    end

    it "does not warn when resource_indicator_validator is set" do
      expect(Rails.logger).not_to receive(:warn).with(/require_resource_indicator/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        resource_indicator_validator ->(_indicators, _client) { true }
        require_resource_indicator true
      end
    end
  end

  describe "revoke_previous_access_token_on_refresh" do
    it "is true by default" do
      expect(config.revoke_previous_access_token_on_refresh).to be(true)
    end

    it "can be disabled" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        revoke_previous_access_token_on_refresh false
      end

      expect(config.revoke_previous_access_token_on_refresh).to be(false)
    end
  end

  describe "scopes" do
    it "has default scopes" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_scopes :public
      end

      expect(config.default_scopes).to include("public")
    end

    it "has optional scopes" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        optional_scopes :write, :update
      end

      expect(config.optional_scopes).to include("write", "update")
    end

    it "has all scopes" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_scopes :normal
        optional_scopes :admin
      end

      expect(config.scopes).to include("normal", "admin")
    end
  end

  describe "scopes_by_grant_type" do
    it "is {} by default" do
      expect(config.scopes_by_grant_type).to eq({})
    end

    it "has hash value" do
      hash = {}
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        scopes_by_grant_type hash
      end

      expect(config.scopes_by_grant_type).to eq(hash)
    end

    it "accepts grant types given as strings" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        scopes_by_grant_type "password" => [:write]
      end

      expect(config.scopes_by_grant_type).to eq(password: [:write])
    end
  end

  describe "use_refresh_token" do
    it "is false by default" do
      expect(config.refresh_token_enabled?).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
      end

      expect(config.refresh_token_enabled?).to be(true)
    end

    it "can accept a boolean parameter" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token false
      end

      expect(config.refresh_token_enabled?).to be(false)
    end

    it "can accept a block parameter" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token { |_context| nil }
      end

      expect(config.refresh_token_enabled?).to be_a(Proc)
    end

    it "does not includes 'refresh_token' in token_grant_flows" do
      expect(config.token_grant_flows).not_to include Doorkeeper::GrantFlow.get("refresh_token")
    end

    it "does not include 'refresh_token' in enabled_grant_flows" do
      expect(config.enabled_grant_flows).not_to include Doorkeeper::GrantFlow.get("refresh_token")
    end

    context "when enabled" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          use_refresh_token
        end
      end

      it "includes 'refresh_token' in token_grant_flows" do
        expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("refresh_token")
      end

      it "includes 'refresh_token' in enabled_grant_flows" do
        expect(config.enabled_grant_flows).to include Doorkeeper::GrantFlow.get("refresh_token")
      end

      it "includes 'refresh_token' in calculate_grant_flows" do
        expect(config.calculate_grant_flows).to include "refresh_token"
      end
    end
  end

  describe "token_reuse_limit" do
    it "is 100 by default" do
      expect(config.token_reuse_limit).to eq(100)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        token_reuse_limit 90
      end

      expect(config.token_reuse_limit).to eq(90)
    end

    it "sets the value to 100 if invalid value is being set" do
      expect(Rails.logger).to receive(:warn).with(/will be set to default 100/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        reuse_access_token
        token_reuse_limit 110
      end

      expect(config.token_reuse_limit).to eq(100)
    end
  end

  describe "pkce_code_challenge_methods" do
    it "is ['plain', 'S256'] by default" do
      expect(config.pkce_code_challenge_methods).to eq(%w[plain S256])
    end

    it "can be set to a valid subset" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        pkce_code_challenge_methods ["S256"]
      end

      expect(config.pkce_code_challenge_methods).to eq(["S256"])
    end

    it "normalizes symbols to strings" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        pkce_code_challenge_methods [:S256]
      end

      expect(config.pkce_code_challenge_methods).to eq(["S256"])
    end

    it "leaves the option undefined when it was not explicitly configured" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      # Validation must not flip the "was it explicitly set?" signal that
      # instance_variable_defined? carries for config options.
      expect(config.instance_variable_defined?(:@pkce_code_challenge_methods)).to be(false)
      expect(config.pkce_code_challenge_methods).to eq(%w[plain S256])
    end

    it "resets to the default when an unknown method is configured" do
      expect(Rails.logger).to receive(:warn).with(/pkce_code_challenge_methods/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        pkce_code_challenge_methods ["plain", "invalid"]
      end

      expect(config.pkce_code_challenge_methods).to eq(%w[plain S256])
    end

    it "rejects a multi-line value that only matches on one line" do
      expect(Rails.logger).to receive(:warn).with(/pkce_code_challenge_methods/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        pkce_code_challenge_methods ["plain\ngarbage"]
      end

      expect(config.pkce_code_challenge_methods).to eq(%w[plain S256])
    end
  end

  describe "enforce_configured_scopes" do
    it "is false by default" do
      expect(config.enforce_configured_scopes?).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        enforce_configured_scopes
      end

      expect(config.enforce_configured_scopes?).to be(true)
    end
  end

  describe "use_client_id_metadata_documents" do
    it "accepts the scope cap as a space-separated String" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_client_id_metadata_documents scopes: "read write"
      end

      expect(config.client_id_metadata_document_scopes.to_a).to eq(%w[read write])
    end

    it "accepts the scope cap as Symbols" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_client_id_metadata_documents scopes: %i[read write]
      end

      expect(config.client_id_metadata_document_scopes.to_a).to eq(%w[read write])
    end
  end

  describe "use_url_path_for_native_authorization" do
    around(:each) do |example|
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_url_path_for_native_authorization
      end

      Rails.application.reload_routes!

      subject { Doorkeeper.configuration }

      example.run

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      Rails.application.reload_routes!
    end

    it "sets the native authorization code route /:code" do
      expect(subject.native_authorization_code_route).to eq("/:code")
    end
  end

  describe "client_credentials" do
    it "prints a deprecation warning message" do
      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] client_credentials has been deprecated and will soon be removed/,
      )

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_params
      end
    end

    it "warns and does not convert an unknown client_credentials method" do
      expect(Kernel).to receive(:warn).with(/\[DOORKEEPER\] client_credentials has been deprecated/).once
      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] Unknown client_credentials method detected: from_digest/,
      ).once
      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] No known client_credentials method detected/,
      ).once

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_digest
      end

      expect(config.instance_variable_defined?(:@client_credentials_methods)).to be false
    end

    it "warns about and wraps a callable client_credentials method in a legacy adapter" do
      expect(Kernel).to receive(:warn).with(/\[DOORKEEPER\] client_credentials has been deprecated/).once
      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] client_credentials callable extractors are deprecated; wrapping it/,
      ).once

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials ->(request) { [request, "secret"] }
      end

      methods = config.instance_variable_get(:@client_credentials_methods)
      expect(methods.size).to eq(1)
      expect(methods.first).to be_a(Doorkeeper::ClientAuthentication::Method)
      expect(methods.first.name).to eq(:legacy_callable)
      expect(methods.first.strategy).to be_a(Doorkeeper::ClientAuthentication::LegacyCallable)
    end

    it "does not append :none to a callable-only configuration" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials ->(request) { [request, "secret"] }
      end

      expect(config.instance_variable_get(:@client_credentials_methods)).not_to include(:none)
    end

    it "converts legacy methods to client_authentication compatible values" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_params
      end

      expect(config.instance_variable_get(:@client_credentials_methods))
        .to eq(%i[client_secret_post none])
    end

    it "appends :none for :from_params to preserve public client support" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_basic, :from_params
      end

      expect(config.instance_variable_get(:@client_credentials_methods))
        .to eq(%i[client_secret_basic client_secret_post none])
    end

    it "does not broaden a Basic-only configuration with :none" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_basic
      end

      expect(config.instance_variable_get(:@client_credentials_methods))
        .to eq(%i[client_secret_basic])
    end
  end

  describe "client_authentication" do
    it "has a default" do
      expect(config.client_authentication)
        .to eq(%i[client_secret_basic client_secret_post none])
    end

    it "honors the varargs form verbatim without appending :none" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        # passed as varargs (not wrapped in an array) — must be honored as-is,
        # not reset to the default (which would silently re-enable :none)
        client_authentication :client_secret_basic, :client_secret_post
      end

      expect(config.client_authentication)
        .to eq(%i[client_secret_basic client_secret_post])
    end

    it "honors a single symbol form" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication :client_secret_basic
      end

      expect(config.client_authentication).to eq(%i[client_secret_basic])
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic]
      end

      expect(config.client_authentication).to eq(%i[client_secret_basic])
    end

    it "warns about unregistered method names" do
      expect(Rails.logger).to receive(:warn).with(
        /Unknown client authentication method\(s\).*:does_not_exist/,
      )

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic, :does_not_exist]
      end
    end

    it "warns instead of raising on a non-symbolizable method name" do
      expect(Rails.logger).to receive(:warn).with(
        /Unknown client authentication method\(s\).*nil/,
      )

      expect do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          client_authentication [:client_secret_basic, nil]
        end
      end.not_to raise_error
    end

    it "logs an error when a typo leaves no usable method" do
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:error).with(/No usable client authentication methods/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_bassic] # deliberate typo -> unregistered
      end
    end

    it "logs an error for an empty client_authentication configuration" do
      expect(Rails.logger).to receive(:error).with(/No usable client authentication methods/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication []
      end
    end
  end

  describe "private_key_jwt server identity" do
    # The audience of a client assertion is built from the server's own
    # identity, so with none configured no audience is acceptable and the
    # method authenticates nobody. That is a deployment mistake worth
    # surfacing at boot rather than one request at a time.
    it "logs an error when private_key_jwt is enabled and the server names itself nowhere" do
      expect(Rails.logger).to receive(:error).with(
        /private_key_jwt client authentication is enabled, but the server identifies itself nowhere/,
      )

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic private_key_jwt]
      end
    end

    it "stays quiet when an issuer identifies the server" do
      expect(Rails.logger).not_to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic private_key_jwt]
        issuer "https://as.example.com"
      end
    end

    # Doorkeeper is configured from an initializer, which can run before (or
    # entirely without) a fully booted Rails application: asking it for
    # default_url_options must not raise on the way to the warning.
    it "logs the error when there is no Rails application to ask" do
      allow(::Rails).to receive(:application).and_return(nil)
      expect(Rails.logger).to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic private_key_jwt]
      end
    end

    it "logs the error when the Rails application has no routes yet" do
      allow(::Rails.application).to receive(:routes).and_return(nil)
      expect(Rails.logger).to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic private_key_jwt]
      end
    end

    it "stays quiet when Rails' default_url_options identifies the server" do
      allow(Rails.application.routes).to receive(:default_url_options).and_return(host: "as.example.com")
      expect(Rails.logger).not_to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic private_key_jwt]
      end
    end

    it "stays quiet when private_key_jwt is not enabled" do
      expect(Rails.logger).not_to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication %i[client_secret_basic]
      end
    end

    it "stays quiet for a legacy client_credentials configuration" do
      allow(Kernel).to receive(:warn)
      expect(Rails.logger).not_to receive(:error).with(/identifies itself nowhere/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_basic
      end
    end
  end

  describe "client_authentication_methods" do
    it "warns at configure time and uses client_authentication when both options are set" do
      allow(Kernel).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(
        /\[DOORKEEPER\] Both client_credentials and client_authentication are set, using client_authentication/,
      )

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_params
        client_authentication [:client_secret_basic]
      end

      expect(config.client_authentication_methods.map(&:name)).to contain_exactly(:client_secret_basic)
    end

    it "uses the deprecated client_credentials option when set on its own" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_params
      end

      expect(config.client_authentication_methods.map(&:name))
        .to eq(%i[client_secret_post none])
    end

    it "returns an array of Doorkeeper::ClientAuthentication::Method" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic, :client_secret_post]
      end

      expect(config.client_authentication_methods.size).to be 2
      expect(config.client_authentication_methods).to all(be_a(Doorkeeper::ClientAuthentication::Method))
    end

    it "ignores an unregistered method name" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic, :does_not_exist]
      end

      expect(config.client_authentication_methods.map(&:name)).to contain_exactly(:client_secret_basic)
    end

    it "drops duplicated method names so each method resolves once" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic, :client_secret_post, :client_secret_basic]
      end

      expect(config.client_authentication_methods.map(&:name))
        .to eq(%i[client_secret_basic client_secret_post])
    end

    it "does not collapse distinct legacy callables sharing the adapter name" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials ->(request) { [request, "one"] }, ->(request) { [request, "two"] }
      end

      # Both adapters are named :legacy_callable; deduplication is by
      # resolved Method identity, so neither of them may be dropped.
      expect(config.client_authentication_methods.map(&:name))
        .to eq(%i[legacy_callable legacy_callable])
    end

    it "resolves a legacy callable extractor through its adapter" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials ->(request) { [request, "secret"] }
      end

      methods = config.client_authentication_methods
      expect(methods.map(&:name)).to eq(%i[legacy_callable])
      expect(methods.first.strategy).to be_a(Doorkeeper::ClientAuthentication::LegacyCallable)
    end
  end

  describe "client_credentials_methods" do
    it "warns and returns legacy method-name symbols (not Method objects) for external callers" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic, :client_secret_post]
      end

      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] Doorkeeper.config.client_credentials_methods has been renamed/,
      )

      # Reverse-mapped to the pre-1840 symbols so consumers such as
      # doorkeeper-openid_connect keep resolving them unchanged.
      expect(config.client_credentials_methods).to eq(%i[from_basic from_params])
    end

    it "maps the default configuration back to legacy symbols" do
      allow(Kernel).to receive(:warn)

      expect(config.client_credentials_methods).to eq(%i[from_basic from_params none])
    end

    it "warns only once across repeated calls" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic]
      end

      expect(Kernel).to receive(:warn).with(
        /client_credentials_methods has been renamed/,
      ).once

      3.times { config.client_credentials_methods }
    end
  end

  describe "force_ssl_in_redirect_uri" do
    it "is true by default in non-development environments" do
      expect(config.force_ssl_in_redirect_uri).to be(true)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        force_ssl_in_redirect_uri(false)
      end

      expect(config.force_ssl_in_redirect_uri).to be(false)
    end

    it "can be a callable object" do
      block = proc { false }
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        force_ssl_in_redirect_uri(&block)
      end

      expect(config.force_ssl_in_redirect_uri).to eq(block)
      expect(config.force_ssl_in_redirect_uri.call).to be(false)
    end
  end

  describe "allow_http_loopback_redirect_uris" do
    it "is false by default" do
      expect(config.allow_http_loopback_redirect_uris).to be(false)
    end
  end

  describe "access_token_methods" do
    it "has defaults order" do
      expect(config.access_token_methods)
        .to eq(%i[from_dpop_authorization from_bearer_authorization from_access_token_param from_bearer_param])
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_methods :from_access_token_param, :from_bearer_param
      end

      expect(config.access_token_methods)
        .to eq(%i[from_access_token_param from_bearer_param])
    end
  end

  describe "forbid_redirect_uri" do
    it "is false by default" do
      expect(config.forbid_redirect_uri.call(URI.parse("https://localhost"))).to be(false)
    end

    it "can be a callable object" do
      block = proc { true }
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        forbid_redirect_uri(&block)
      end

      expect(config.forbid_redirect_uri).to eq(block)
      expect(config.forbid_redirect_uri.call).to be(true)
    end
  end

  describe "enable_dynamic_scopes" do
    it "is disabled by default" do
      expect(Doorkeeper.config.enable_dynamic_scopes?).not_to be(true)
    end

    context "when enabled with default delimiter" do
      before do
        Doorkeeper.configure do
          enable_dynamic_scopes
        end
      end

      it "returns true" do
        expect(Doorkeeper.config.enable_dynamic_scopes?).to be(true)
        expect(Doorkeeper.config.dynamic_scopes_delimiter).to eq(":")
      end
    end

    context "when enabled with custom delimiter" do
      before do
        Doorkeeper.configure do
          enable_dynamic_scopes(delimiter: "-")
        end
      end

      it "returns true" do
        expect(Doorkeeper.config.enable_dynamic_scopes?).to be(true)
        expect(Doorkeeper.config.dynamic_scopes_delimiter).to eq("-")
      end
    end
  end

  describe "enable_application_owner" do
    it "is disabled by default" do
      expect(Doorkeeper.config.enable_application_owner?).not_to be(true)
    end

    if DOORKEEPER_ORM == :active_record
      context "when enabled without confirmation", active_record: true do
        # The owner association is wired at include time (#1831), so the model
        # is built after `enable_application_owner` has been configured.
        let(:application_with_owner) { build_application_model }

        before do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            enable_application_owner
          end
        end

        it "adds support for application owner" do
          instance = application_with_owner.new(FactoryBot.attributes_for(:application))

          expect(instance).to respond_to :owner
          expect(instance).to be_valid
        end

        it "Doorkeeper.configuration.confirm_application_owner? returns false" do
          expect(Doorkeeper.config.confirm_application_owner?).not_to be(true)
        end
      end
    end

    if DOORKEEPER_ORM == :active_record
      context "when enabled with confirmation set to true", active_record: true do
        # The owner association is wired at include time (#1831), so the model
        # is built after `enable_application_owner` has been configured.
        let(:application_with_owner) { build_application_model(name: "ApplicationWithOwner") }

        before do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            enable_application_owner confirmation: true
          end
        end

        it "adds support for application owner" do
          instance = application_with_owner.new(FactoryBot.attributes_for(:application))

          expect(instance).to respond_to :owner
          expect(instance).not_to be_valid
          expect(instance.errors[:owner]).to be_present
        end

        it "Doorkeeper.configuration.confirm_application_owner? returns true" do
          expect(Doorkeeper.config.confirm_application_owner?).to be(true)
        end
      end
    end
  end

  describe "realm" do
    it "is 'Doorkeeper' by default" do
      expect(Doorkeeper.config.realm).to eq("Doorkeeper")
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        realm "Example"
      end

      expect(config.realm).to eq("Example")
    end
  end

  describe "grant_flows" do
    it "is set to all grant flows by default" do
      expect(Doorkeeper.config.grant_flows)
        .to eq(%w[authorization_code client_credentials])
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        grant_flows %w[authorization_code implicit]
      end

      expect(config.grant_flows).to eq %w[authorization_code implicit]
    end

    context "when including 'authorization_code'" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows ["authorization_code"]
        end
      end

      it "includes 'authorization_code' in authorization_response_flows" do
        expect(config.authorization_response_flows).to include Doorkeeper::GrantFlow.get("authorization_code")
      end

      it "includes 'authorization_code' in token_grant_flows" do
        expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("authorization_code")
      end
    end

    context "when including 'implicit'" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows ["implicit"]
        end
      end

      it "includes 'implicit' in authorization_response_flows" do
        expect(config.authorization_response_flows).to include Doorkeeper::GrantFlow.get("implicit")
      end
    end

    context "when including 'password'" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows ["password"]
        end
      end

      it "includes 'password' in token_grant_flows" do
        expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("password")
      end
    end

    context "when including 'client_credentials'" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows ["client_credentials"]
        end
      end

      it "includes 'client_credentials' in token_grant_flows" do
        expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("client_credentials")
      end
    end

    context "when including a grant flow deprecated by RFC 9700" do
      it "warns at configuration time when 'implicit' is enabled" do
        expect(Rails.logger).to receive(:warn).with(/\[DOORKEEPER\] The implicit grant flow is deprecated by RFC 9700/).once

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[authorization_code implicit]
        end
      end

      it "warns at configuration time when 'password' is enabled" do
        expect(Rails.logger).to receive(:warn).with(/\[DOORKEEPER\] The password grant flow is deprecated by RFC 9700/).once

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[authorization_code password]
        end
      end

      it "warns once per deprecated grant flow when both are enabled" do
        expect(Rails.logger).to receive(:warn).with(/The implicit grant flow is deprecated/).once
        expect(Rails.logger).to receive(:warn).with(/The password grant flow is deprecated/).once

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[implicit password]
        end
      end

      it "does not warn for 'authorization_code' and 'client_credentials'" do
        expect(Rails.logger).not_to receive(:warn).with(/grant flow is deprecated/)

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[authorization_code client_credentials]
        end
      end

      context "when enabled through a registered alias" do
        around do |example|
          origin_aliases = Doorkeeper::GrantFlow::Registry.aliases.deep_dup
          Doorkeeper::GrantFlow.register_alias("legacy_implicit", as: %w[authorization_code implicit])
          Doorkeeper::GrantFlow.register_alias("legacy_password", as: %w[authorization_code password])
          example.run
          Doorkeeper::GrantFlow::Registry.aliases = origin_aliases
        end

        it "warns when an alias expands to 'implicit'" do
          expect(Rails.logger).to receive(:warn).with(/The implicit grant flow is deprecated/).once
          expect(Rails.logger).not_to receive(:warn).with(/The password grant flow is deprecated/)

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            grant_flows %w[legacy_implicit]
          end

          expect(config.authorization_response_flows).to include Doorkeeper::GrantFlow.get("implicit")
        end

        it "warns when an alias expands to 'password'" do
          expect(Rails.logger).to receive(:warn).with(/The password grant flow is deprecated/).once
          expect(Rails.logger).not_to receive(:warn).with(/The implicit grant flow is deprecated/)

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            grant_flows %w[legacy_password]
          end

          expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("password")
        end

        it "warns once per deprecated grant flow when an alias and a direct entry both enable it" do
          expect(Rails.logger).to receive(:warn).with(/The implicit grant flow is deprecated/).once

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            grant_flows %w[legacy_implicit implicit]
          end
        end
      end
    end

    context "when including 'refresh_token'" do
      it "warns when use_refresh_token is not configured" do
        expect(Rails.logger).to receive(:warn).with(/refresh tokens will not be issued/)

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[authorization_code refresh_token]
        end

        expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("refresh_token")
      end

      it "includes 'refresh_token' only once when use_refresh_token is also configured" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[authorization_code refresh_token]
          use_refresh_token
        end

        expect(config.calculate_grant_flows.count("refresh_token")).to eq(1)
        expect(config.token_grant_flows.count(Doorkeeper::GrantFlow.get("refresh_token"))).to eq(1)
      end

      context "when enabled through a registered alias" do
        around do |example|
          origin_aliases = Doorkeeper::GrantFlow::Registry.aliases.deep_dup
          Doorkeeper::GrantFlow.register_alias("refreshable_code", as: %w[authorization_code refresh_token])
          example.run
          Doorkeeper::GrantFlow::Registry.aliases = origin_aliases
        end

        it "warns when use_refresh_token is not configured" do
          expect(Rails.logger).to receive(:warn).with(/refresh tokens will not be issued/)

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            grant_flows %w[refreshable_code]
          end

          expect(config.token_grant_flows).to include Doorkeeper::GrantFlow.get("refresh_token")
        end

        it "does not warn when use_refresh_token is configured" do
          expect(Rails.logger).not_to receive(:warn).with(/refresh tokens will not be issued/)

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            grant_flows %w[refreshable_code]
            use_refresh_token
          end
        end
      end
    end
  end

  describe "private_key_jwt_replay_guard" do
    it "defaults to nil, which selects the built-in process-local guard" do
      Doorkeeper.configure { orm DOORKEEPER_ORM }

      expect(config.private_key_jwt_replay_guard).to be_nil
    end

    it "accepts a custom store" do
      guard = double("replay guard")

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        private_key_jwt_replay_guard guard
      end

      expect(config.private_key_jwt_replay_guard).to be(guard)
    end
  end

  describe "private_key_jwt_jwks_cache" do
    it "defaults to nil, which selects the built-in process-local cache" do
      Doorkeeper.configure { orm DOORKEEPER_ORM }

      expect(config.private_key_jwt_jwks_cache).to be_nil
    end

    it "accepts a custom cache" do
      cache = Doorkeeper::DocumentCache.new(ttl: 300)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        private_key_jwt_jwks_cache cache
      end

      expect(config.private_key_jwt_jwks_cache).to be(cache)
    end
  end

  describe "issuer format validation" do
    def configure_issuer(value)
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        issuer value
      end
    end

    it "does not warn when no issuer is configured" do
      expect(Rails.logger).not_to receive(:warn).with(/is not RFC-compliant/)

      Doorkeeper.configure { orm DOORKEEPER_ORM }
    end

    it "does not warn for a compliant host-only https issuer" do
      expect(Rails.logger).not_to receive(:warn)

      configure_issuer "https://auth.example.com"
    end

    it "does not warn for a host-only https issuer with a root path" do
      expect(Rails.logger).not_to receive(:warn)

      configure_issuer "https://auth.example.com/"
    end

    it "warns for a non-https issuer" do
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(/is not RFC-compliant/)

      configure_issuer "http://auth.example.com"
    end

    it "warns for an issuer with a query component" do
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(/is not RFC-compliant/)

      configure_issuer "https://auth.example.com?foo=bar"
    end

    it "warns for an issuer with a fragment component" do
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(/is not RFC-compliant/)

      configure_issuer "https://auth.example.com#frag"
    end

    ["https:foo", "https:///foo", "https://"].each do |value|
      it "warns for an https issuer without a host (#{value.inspect})" do
        allow(Rails.logger).to receive(:warn)
        expect(Rails.logger).to receive(:warn).with(/is not RFC-compliant/)

        configure_issuer value
      end
    end

    it "redacts userinfo from the warning so credentials are not logged" do
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(
        satisfy { |msg| msg.include?("//***@") && !msg.include?("s3cret") },
      )

      configure_issuer "http://user:s3cret@auth.example.com"
    end

    context "with a path-bearing issuer (metadata discoverability)" do
      it "warns that a path-bearing issuer is not discoverable" do
        allow(Rails.logger).to receive(:warn)
        expect(Rails.logger).to receive(:warn).with(/has a path component/)

        configure_issuer "https://auth.example.com/tenant"
      end

      it "does not warn for a host-only issuer" do
        expect(Rails.logger).not_to receive(:warn).with(/has a path component/)

        configure_issuer "https://auth.example.com"
      end

      it "does not warn for a root path" do
        expect(Rails.logger).not_to receive(:warn).with(/has a path component/)

        configure_issuer "https://auth.example.com/"
      end
    end
  end

  describe "access_token_generator" do
    it "is 'Doorkeeper::OAuth::Helpers::UniqueToken' by default" do
      expect(Doorkeeper.configuration.access_token_generator).to(
        eq("Doorkeeper::OAuth::Helpers::UniqueToken"),
      )
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "Example"
      end
      expect(config.access_token_generator).to eq("Example")
    end
  end

  describe "refresh_token_generator" do
    it "is 'Doorkeeper::OAuth::Helpers::UniqueToken' by default" do
      expect(Doorkeeper.configuration.refresh_token_generator).to(
        eq("Doorkeeper::OAuth::Helpers::UniqueToken"),
      )
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        refresh_token_generator "Example"
      end
      expect(config.refresh_token_generator).to eq("Example")
    end
  end

  describe "custom_access_token_attributes" do
    it "is '[]' by default" do
      expect(Doorkeeper.configuration.custom_access_token_attributes).to(eq([]))
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        custom_access_token_attributes [:tenant_name]
      end
      expect(config.custom_access_token_attributes).to eq([:tenant_name])
    end
  end

  describe "application_secret_generator" do
    it "is 'Doorkeeper::OAuth::Helpers::UniqueToken' by default" do
      expect(Doorkeeper.configuration.application_secret_generator).to(
        eq("Doorkeeper::OAuth::Helpers::UniqueToken"),
      )
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        application_secret_generator "Example"
      end
      expect(config.application_secret_generator).to eq("Example")
    end
  end

  describe "default_generator_method" do
    it "is :urlsafe_base64 by default" do
      expect(Doorkeeper.configuration.default_generator_method)
        .to eq(:urlsafe_base64)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        default_generator_method :hex
      end

      expect(config.default_generator_method).to eq(:hex)
    end
  end

  describe "base_controller" do
    context "when default value set" do
      it { expect(Doorkeeper.configuration.base_controller).to be_an_instance_of(Proc) }

      it "resolves to a ApplicationController::Base in default mode" do
        expect(Doorkeeper.configuration.resolve_controller(:base))
          .to eq(ActionController::Base)
      end

      it "resolves to a ApplicationController::API in api_only mode" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          api_only
        end

        expect(Doorkeeper.configuration.resolve_controller(:base))
          .to eq(ActionController::API)
      end
    end

    context "when custom value set" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          base_controller "ApplicationController"
        end
      end

      it { expect(Doorkeeper.config.base_controller).to eq("ApplicationController") }
    end
  end

  describe "base_metal_controller" do
    context "when default value set" do
      it { expect(Doorkeeper.config.base_metal_controller).to eq("ActionController::API") }
    end

    context "when custom value set" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          base_metal_controller { "ApplicationController" }
        end
      end

      it { expect(Doorkeeper.configuration.resolve_controller(:base_metal)).to eq(ApplicationController) }
    end
  end

  if DOORKEEPER_ORM == :active_record
    class FakeCustomModel < ::ActiveRecord::Base
    end

    describe "access_token_class" do
      it "uses default doorkeeper value" do
        expect(config.access_token_class).to eq("Doorkeeper::AccessToken")
        expect(config.access_token_model).to be(Doorkeeper::AccessToken)
      end

      it "can change the value" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          access_token_class "FakeCustomModel"
        end

        expect(config.access_token_class).to eq("FakeCustomModel")
        expect(config.access_token_model).to be(FakeCustomModel)
      end
    end

    describe "access_grant_class" do
      it "uses default doorkeeper value" do
        expect(config.access_grant_class).to eq("Doorkeeper::AccessGrant")
        expect(config.access_grant_model).to be(Doorkeeper::AccessGrant)
      end

      it "can change the value" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          access_grant_class "FakeCustomModel"
        end

        expect(config.access_grant_class).to eq("FakeCustomModel")
        expect(config.access_grant_model).to be(FakeCustomModel)
      end
    end

    describe "application_class" do
      it "uses default doorkeeper value" do
        expect(config.application_class).to eq("Doorkeeper::Application")
        expect(config.application_model).to be(Doorkeeper::Application)
      end

      it "can change the value" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          application_class "FakeCustomModel"
        end

        expect(config.application_class).to eq("FakeCustomModel")
        expect(config.application_model).to be(FakeCustomModel)
      end
    end
  end

  describe "api_only" do
    it "is false by default" do
      expect(config.api_only).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        api_only
      end

      expect(config.api_only).to be(true)
    end
  end

  describe "token_lookup_batch_size" do
    it "uses default doorkeeper value" do
      expect(config.token_lookup_batch_size).to eq(10_000)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        token_lookup_batch_size 100_000
      end

      expect(config.token_lookup_batch_size).to eq(100_000)
    end
  end

  describe "strict_content_type" do
    it "is false by default" do
      expect(config.enforce_content_type).to be(false)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        enforce_content_type
      end

      expect(config.enforce_content_type).to be(true)
    end
  end

  describe "handle_auth_errors" do
    it "is set to render by default" do
      expect(Doorkeeper.config.handle_auth_errors).to eq(:render)
    end

    it "can change the value" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        handle_auth_errors :raise
      end
      expect(config.handle_auth_errors).to eq(:raise)
    end
  end

  describe "token_secret_strategy" do
    it "is plain by default" do
      expect(config.token_secret_strategy).to eq(Doorkeeper::SecretStoring::Plain)
      expect(config.token_secret_fallback_strategy).to be_nil
    end

    context "when provided" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          hash_token_secrets
        end
      end

      it "enables hashing for applications" do
        expect(config.token_secret_strategy).to eq(Doorkeeper::SecretStoring::Sha256Hash)
        expect(config.token_secret_fallback_strategy).to be_nil
      end
    end

    context "when manually provided with invalid constant" do
      it "raises an exception" do
        expect do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            hash_token_secrets using: "does not exist"
          end
        end.to raise_error(NameError)
      end
    end

    context "when manually provided with invalid option" do
      it "raises an exception" do
        expect do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            hash_token_secrets using: "Doorkeeper::SecretStoring::BCrypt"
          end
        end.to raise_error(
          ArgumentError,
          /can only be used for storing application secrets/,
        )
      end
    end

    context "when provided with fallback" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          hash_token_secrets fallback: :plain
        end
      end

      it "enables hashing for applications" do
        expect(config.token_secret_strategy).to eq(Doorkeeper::SecretStoring::Sha256Hash)
        expect(config.token_secret_fallback_strategy).to eq(Doorkeeper::SecretStoring::Plain)
      end
    end

    describe "hash_token_secrets together with reuse_access_token" do
      it "disables reuse_access_token" do
        expect(Rails.logger).to receive(:warn).with(/reuse_access_token will be disabled/)

        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          reuse_access_token
          hash_token_secrets
        end

        expect(config.reuse_access_token).to be(false)
      end
    end
  end

  describe "configure_secrets_for" do
    let(:builder) { Doorkeeper::Config::Builder.new(described_class.new) }

    it "only knows application and token secrets" do
      expect do
        builder.send(:configure_secrets_for, :grant, using: "::Doorkeeper::SecretStoring::Plain", fallback: nil)
      end.to raise_error(ArgumentError, "Invalid type grant")
    end
  end

  describe "deprecated" do
    let(:builder) { Doorkeeper::Config::Builder.new(described_class.new) }

    it "warns with the option name alone when no message is given" do
      expect(Kernel).to receive(:warn).with("[DOORKEEPER] some_option has been deprecated and will soon be removed")

      builder.send(:deprecated, :some_option)
    end

    it "appends the message when one is given" do
      expect(Kernel).to receive(:warn).with(
        "[DOORKEEPER] some_option has been deprecated and will soon be removed\nUse other_option instead",
      )

      builder.send(:deprecated, :some_option, "Use other_option instead")
    end
  end

  describe "application_secret_strategy" do
    it "is plain by default" do
      expect(config.application_secret_strategy).to eq(Doorkeeper::SecretStoring::Plain)
      expect(config.application_secret_fallback_strategy).to be_nil
    end

    context "when provided" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          hash_application_secrets
        end
      end

      it "enables hashing for applications" do
        expect(config.application_secret_strategy).to eq(Doorkeeper::SecretStoring::Sha256Hash)
        expect(config.application_secret_fallback_strategy).to be_nil
      end
    end

    context "when manually provided with invalid constant" do
      it "raises an exception" do
        expect do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            hash_application_secrets using: "does not exist"
          end
        end.to raise_error(NameError)
      end
    end

    context "when provided with fallback" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          hash_application_secrets fallback: :plain
        end
      end

      it "enables hashing for applications" do
        expect(config.application_secret_strategy).to eq(Doorkeeper::SecretStoring::Sha256Hash)
        expect(config.application_secret_fallback_strategy).to eq(Doorkeeper::SecretStoring::Plain)
      end
    end
  end

  describe "options deprecation" do
    it "prints a warning message when an option is deprecated" do
      expect(Kernel).to receive(:warn).with(
        /\[DOORKEEPER\] native_redirect_uri has been deprecated and will soon be removed/,
      )
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        native_redirect_uri "urn:ietf:wg:oauth:2.0:oob"
      end
    end
  end

  describe "deprecated_authorization_flows" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end
    end

    it "returns no flows when calculate_authorization_response_types is not patched" do
      expect(config.deprecated_authorization_flows).to eq([])
    end

    it "warns and wraps patched response types into fallback flows" do
      allow(Doorkeeper.config)
        .to receive(:calculate_authorization_response_types).and_return(["custom_type"])

      expect(Kernel).to receive(:warn).with(
        /don't patch Doorkeeper::Config#calculate_authorization_response_types/,
      )

      flows = config.deprecated_authorization_flows

      expect(flows.map(&:class)).to eq([Doorkeeper::GrantFlow::FallbackFlow])
      expect(flows.first.name).to eq("custom_type")
      expect(flows.first.matches_response_type?("custom_type")).to be(true)
    end
  end

  describe "calculate_token_grant_types" do
    it "includes refresh_token when refresh tokens are enabled" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
      end

      expect(config.calculate_token_grant_types).to include("refresh_token")
    end

    it "excludes implicit and refresh_token otherwise" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        grant_flows %w[authorization_code implicit]
      end

      expect(config.calculate_token_grant_types).to eq(%w[authorization_code])
    end
  end

  describe "#clear_cache!" do
    it "makes model resolution pick up configuration changes" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      expect(config.access_token_model).to eq(Doorkeeper::AccessToken)

      config_is_set(:access_token_class, "Doorkeeper::AccessGrant")
      expect(config.access_token_model).to eq(Doorkeeper::AccessToken)

      config.clear_cache!
      expect(config.access_token_model).to eq(Doorkeeper::AccessGrant)
    end
  end

  describe "secret fallback strategy warning" do
    let(:migration_period) { /\[DOORKEEPER\] hash_\w+_secrets is configured with a fallback strategy/ }
    let(:plaintext_note) { /is itself a valid credential/ }

    it "warns when token secrets fall back to plain" do
      expect(Rails.logger).to receive(:warn).with(
        /hash_token_secrets is configured with a fallback strategy \(Doorkeeper::SecretStoring::Plain\)/,
      ).once

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_token_secrets fallback: :plain
      end
    end

    it "warns when application secrets fall back to plain" do
      expect(Rails.logger).to receive(:warn).with(
        /hash_application_secrets is configured with a fallback strategy \(Doorkeeper::SecretStoring::Plain\)/,
      ).once

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_application_secrets fallback: :plain
      end
    end

    it "warns once per configured fallback" do
      expect(Rails.logger).to receive(:warn).with(migration_period).twice

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_token_secrets fallback: :plain
        hash_application_secrets fallback: :plain
      end
    end

    it "says that the stored value is itself a credential when falling back to plain" do
      expect(Rails.logger).to receive(:warn).with(plaintext_note).once

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_token_secrets fallback: :plain
      end
    end

    # A fallback to another hashing strategy still transforms what it stores,
    # so the stored value is not a credential on its own - only the reminder to
    # remove the option applies.
    it "does not say so for a fallback to another hashing strategy" do
      expect(Rails.logger).to receive(:warn).with(migration_period).once
      expect(Rails.logger).not_to receive(:warn).with(plaintext_note)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_application_secrets using: "::Doorkeeper::SecretStoring::BCrypt",
                                 fallback: "::Doorkeeper::SecretStoring::Sha256Hash"
      end
    end

    it "does not warn when hashing is enabled without a fallback" do
      expect(Rails.logger).not_to receive(:warn).with(migration_period)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_token_secrets
        hash_application_secrets
      end
    end

    it "does not warn when no hashing is configured" do
      expect(Rails.logger).not_to receive(:warn).with(migration_period)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end
    end
  end

  describe "hash_application_secrets with a custom fallback strategy" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        hash_application_secrets using: "::Doorkeeper::SecretStoring::BCrypt",
                                 fallback: "::Doorkeeper::SecretStoring::Sha256Hash"
      end
    end

    it "constantizes the custom fallback strategy" do
      expect(config.application_secret_strategy).to eq(Doorkeeper::SecretStoring::BCrypt)
      expect(config.application_secret_fallback_strategy).to eq(Doorkeeper::SecretStoring::Sha256Hash)
    end
  end

  describe "pkce_code_challenge_methods_supported" do
    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end
    end

    it "returns an empty array when the access grant model does not support PKCE" do
      allow(config.access_grant_model).to receive(:pkce_supported?).and_return(false)

      expect(config.pkce_code_challenge_methods_supported).to eq([])
    end
  end

  describe "allow_token_introspection default policy" do
    let(:policy) { config.allow_token_introspection }

    before do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end
    end

    it "authorizes any client to introspect a token that has no application" do
      token = double(application: nil)

      expect(policy.call(token, double(id: 5), nil)).to be(true)
    end

    it "authorizes introspection of a missing token so the endpoint can answer active: false" do
      expect(policy.call(nil, double(id: 5), nil)).to be(true)
    end
  end

  describe "custom_metadata validation" do
    it "warns and falls back to an empty hash for non-Hash values" do
      expect(Rails.logger).to receive(:warn).with(/invalid value for custom_metadata/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        custom_metadata "not-a-hash"
      end

      expect(Doorkeeper.config.custom_metadata).to eq({})
    end
  end

  describe "boolean flags set by the builder DSL" do
    it "enables revoke_previous_client_credentials_token" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        revoke_previous_client_credentials_token
      end

      expect(config.revoke_previous_client_credentials_token?).to be(true)
    end

    it "enables revoke_previous_authorization_code_token" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        revoke_previous_authorization_code_token
      end

      expect(config.revoke_previous_authorization_code_token?).to be(true)
    end

    it "enables force_pkce" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        force_pkce
      end

      expect(config.force_pkce?).to be(true)
    end

    it "enables validate_client_before_resource_owner_authentication" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        validate_client_before_resource_owner_authentication
      end

      expect(config.validate_client_before_resource_owner_authentication?).to be(true)
    end

    it "enables use_polymorphic_resource_owner" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_polymorphic_resource_owner
      end

      expect(config.polymorphic_resource_owner?).to be(true)
    end
  end

  describe "issuer that cannot be parsed as a URI" do
    it "warns about the non-compliant issuer" do
      expect(Rails.logger).to receive(:warn).with(/is not RFC-compliant/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        issuer "not a valid uri"
      end
    end
  end

  describe "force_dpop" do
    it "is disabled by default" do
      expect(config.force_dpop?).to be(false)
    end

    it "can be enabled" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        force_dpop
      end

      expect(config.force_dpop?).to be(true)
    end

    it "warns when the access token model does not support dpop" do
      allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false)
      expect(Rails.logger).to receive(:warn).with(/force_dpop is enabled but .* has no/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        force_dpop
      end
    end

    it "does not warn when force_dpop is disabled and dpop is unsupported" do
      allow(Doorkeeper::AccessToken).to receive(:dpop_supported?).and_return(false)
      expect(Rails.logger).not_to receive(:warn).with(/force_dpop/)

      Doorkeeper.configure { orm DOORKEEPER_ORM }
    end

    it "skips the warning when the schema cannot be read yet" do
      allow(Doorkeeper::AccessToken).to \
        receive(:dpop_supported?).and_raise(ActiveRecord::StatementInvalid)

      expect(Rails.logger).not_to receive(:warn).with(/force_dpop/)

      expect do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          force_dpop
        end
      end.not_to raise_error
    end
  end

  describe "dpop_signature_algorithms" do
    it "is ['ES256', 'PS256'] by default" do
      expect(config.dpop_signature_algorithms).to eq(%w[ES256 PS256])
    end

    it "can be set to a valid subset of the supported algorithms" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        dpop_signature_algorithms ["ES256"]
      end

      expect(config.dpop_signature_algorithms).to eq(["ES256"])
    end

    it "normalizes symbols to strings" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        dpop_signature_algorithms [:ES256]
      end

      expect(config.dpop_signature_algorithms).to eq(["ES256"])
    end

    it "leaves the option undefined when it was not explicitly configured" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
      end

      # Validation must not flip the "was it explicitly set?" signal that
      # instance_variable_defined? carries for config options.
      expect(config.instance_variable_defined?(:@dpop_signature_algorithms)).to be(false)
      expect(config.dpop_signature_algorithms).to eq(%w[ES256 PS256])
    end

    it "resets to the default when an unsupported algorithm is configured" do
      expect(Rails.logger).to receive(:warn).with(/dpop_signature_algorithms/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        dpop_signature_algorithms ["ES256", "none"]
      end

      expect(config.dpop_signature_algorithms).to eq(%w[ES256 PS256])
    end

    it "resets to the default when configured empty" do
      expect(Rails.logger).to receive(:warn).with(/dpop_signature_algorithms/)

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        dpop_signature_algorithms []
      end

      expect(config.dpop_signature_algorithms).to eq(%w[ES256 PS256])
    end
  end
end
