# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::OAuth::ClientIdMetadataDocument do
  let(:client_id) { "https://client.example.com/oauth/metadata.json" }
  let(:redirect_uri) { "https://client.example.com/callback" }

  before do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      use_client_id_metadata_documents
      default_scopes :public
    end
    described_class.cache.clear
    allow(Resolv).to receive(:getaddresses).and_return(["93.184.216.34"])
    stub_request(:get, client_id).to_return(
      status: 200,
      body: { client_id: client_id, redirect_uris: [redirect_uri], token_endpoint_auth_method: "none" }.to_json,
    )
  end

  # What a concurrent first request leaves behind: the materialized public client row for +uid+.
  def insert_row(uid, at: Time.current)
    FactoryBot.create(:application, uid: uid, name: "concurrent", redirect_uri: redirect_uri, scopes: "public",
                                    confidential: false, client_id_metadata_materialized_at: at,
                                    created_at: at, updated_at: at,)
  end

  # The first write loses to a concurrent first request that wrote +uid+; later calls run as usual.
  def lose_first_write_to(uid)
    calls = 0
    allow(Doorkeeper::Application).to receive(:with_primary_role).and_wrap_original do |original, &block|
      next original.call(&block) unless (calls += 1) == 1

      insert_row(uid)
      raise ActiveRecord::RecordNotUnique
    end
  end

  it "returns the row a concurrent first request wrote" do
    lose_first_write_to(client_id)

    expect(described_class.application(client_id)).to have_attributes(name: "concurrent")
  end

  it "returns the row a concurrent first request committed before this one validated" do
    insert_row(client_id)
    calls = 0
    allow(Doorkeeper::Application).to receive(:by_uid).and_wrap_original do |original, uid|
      original.call(uid) unless (calls += 1) == 1
    end

    expect(described_class.application(client_id)).to have_attributes(name: "concurrent")
  end

  if DOORKEEPER_ORM == :active_record
    it "returns the row a concurrent first request committed during the fetch, with the query cache on" do
      insert = <<~SQL.squish
        INSERT INTO oauth_applications
          (name, uid, redirect_uri, scopes, confidential, client_id_metadata_materialized_at, created_at, updated_at)
        VALUES ('concurrent', ?, ?, 'public', 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      SQL
      stub_request(:get, client_id).to_return do
        # Written past Active Record, as another connection's write is: it leaves this one's query cache alone.
        Doorkeeper::Application.connection.raw_connection.execute(insert, [client_id, redirect_uri])
        { status: 200,
          body: { client_id: client_id, redirect_uris: [redirect_uri], token_endpoint_auth_method: "none" }.to_json, }
      end

      Doorkeeper::Application.cache do
        expect(described_class.application(client_id)).to have_attributes(name: "concurrent")
      end
    end
  end

  it "refuses a known client whose update fails rather than returning it unsaved" do
    insert_row(client_id, at: 1.day.ago)
    row = Doorkeeper::Application.find_by(uid: client_id)
    allow(Doorkeeper::Application).to receive(:by_uid).and_return(row)
    allow(row).to receive(:save).and_return(false)

    expect(described_class.application(client_id)).to be_nil
  end

  context "with a document preferring private_key_jwt, on a server offering it" do
    before do
      config_is_set(:client_authentication, %i[none private_key_jwt])
      stub_request(:get, client_id).to_return(
        status: 200,
        body: { client_id: client_id, redirect_uris: [redirect_uri], token_endpoint_auth_method: "private_key_jwt",
                token_endpoint_auth_methods_supported: %w[none private_key_jwt],
                jwks_uri: "https://client.example.com/jwks.json", }.to_json,
      )
    end

    it "makes a public client without a secret confidential" do
      insert_row(client_id, at: 1.day.ago).update_column(:secret, nil)

      expect(described_class.application(client_id)).to have_attributes(confidential: true, persisted?: true, changed?: false)
    end

    it "keeps the client public where the model has no jwks_uri column" do
      insert_row(client_id, at: 1.day.ago)
      row = Doorkeeper::Application.find_by(uid: client_id)
      allow(Doorkeeper::Application).to receive(:by_uid).and_return(row)
      allow(row).to receive(:respond_to?).and_call_original
      allow(row).to receive(:respond_to?).with(:jwks_uri=).and_return(false)

      expect(described_class.application(client_id)).to have_attributes(confidential: false, jwks_uri: nil)
    end
  end

  context "with a document naming a logo_uri" do
    def stub_document(logo_uri)
      stub_request(:get, client_id).to_return(
        status: 200,
        body: { client_id: client_id, redirect_uris: [redirect_uri], token_endpoint_auth_method: "none",
                logo_uri: logo_uri, }.compact.to_json,
      )
    end

    it "keeps an https logo_uri" do
      stub_document("https://client.example.com/logo.png")

      expect(described_class.application(client_id)).to have_attributes(logo_uri: "https://client.example.com/logo.png")
    end

    it "keeps a logo_uri at the 2048-character limit" do
      logo_uri = "https://client.example.com/".ljust(2048, "a")
      stub_document(logo_uri)

      expect(described_class.application(client_id)).to have_attributes(persisted?: true, logo_uri: logo_uri)
    end

    ["http://client.example.com/logo.png", "javascript:alert(1)", "https://user@client.example.com/logo.png",
     "https://client.example.com/logo.png#x", "https://client.example.com/a b.png",
     "https://client.example.com/<logo>.png", "mailto:foo",
     "https://client.example.com:0/logo.png", "https://client.example.com:65536/logo.png",
     "https://client.example.com/".ljust(2049, "a"),
     "https://client.example.com/logo.png?x=\u0000", 42,].each do |logo_uri|
      it "drops #{logo_uri.inspect} without refusing the client" do
        stub_document(logo_uri)

        expect(described_class.application(client_id)).to have_attributes(persisted?: true, logo_uri: nil)
      end
    end

    it "clears the logo when the document stops naming one" do
      insert_row(client_id, at: 1.day.ago).update_column(:logo_uri, "https://client.example.com/old.png")
      stub_document(nil)

      expect(described_class.application(client_id)).to have_attributes(logo_uri: nil)
    end

    it "leaves a model without a logo_uri column alone" do
      stub_document("https://client.example.com/logo.png")
      insert_row(client_id, at: 1.day.ago)
      row = Doorkeeper::Application.find_by(uid: client_id)
      allow(Doorkeeper::Application).to receive(:by_uid).and_return(row)
      allow(row).to receive(:respond_to?).and_call_original
      allow(row).to receive(:respond_to?).with(:logo_uri=).and_return(false)

      expect(described_class.application(client_id)).to have_attributes(persisted?: true, logo_uri: nil)
    end
  end

  context "with a document that leaves private_key_jwt as the only method, where the model has no jwks_uri column" do
    let(:row) { insert_row(client_id, at: 1.day.ago) }

    before do
      allow(Doorkeeper::Application).to receive(:by_uid).and_return(row)
      allow(row).to receive(:respond_to?).and_call_original
      allow(row).to receive(:respond_to?).with(:jwks_uri=).and_return(false)
    end

    def serve(methods)
      stub_request(:get, client_id).to_return(
        status: 200,
        body: { client_id: client_id, redirect_uris: [redirect_uri], token_endpoint_auth_methods_supported: methods,
                jwks_uri: "https://client.example.com/jwks.json", }.to_json,
      )
    end

    it "refuses a document declaring nothing else, rather than keeping a public client" do
      config_is_set(:client_authentication, %i[none private_key_jwt])
      serve(%w[private_key_jwt])
      allow(Rails.logger).to receive(:warn)
      expect(Rails.logger).to receive(:warn).with(/refused: needs a jwks_uri column for private_key_jwt/)

      expect(described_class.application(client_id)).to be_nil
    end

    it "refuses a document declaring none as well, on a server not offering none" do
      config_is_set(:client_authentication, %i[private_key_jwt])
      serve(%w[none private_key_jwt])

      expect(described_class.application(client_id)).to be_nil
    end
  end

  it "does not take a concurrent row for another client_id that a loose collation matches" do
    allow(Doorkeeper::Application).to receive(:by_uid) do |uid|
      Doorkeeper::Application.all.find { |application| application.uid.casecmp?(uid.to_s) }
    end
    lose_first_write_to(client_id.sub("oauth", "OAuth"))

    expect(described_class.application(client_id)).to be_nil
  end

  it "logs a refusal on one line, whatever bytes the document's host sent" do
    expect(Rails.logger).to receive(:warn).with("[DOORKEEPER] client_id #{client_id} refused: its document could not be fetched: a?b?[31m?c ?")

    described_class.log_refusal(client_id, "its document could not be fetched: a\nb\e[31m\u202Ec \xFF".b)
  end
end
