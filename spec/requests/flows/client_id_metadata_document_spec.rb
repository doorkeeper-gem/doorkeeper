# frozen_string_literal: true

require "spec_helper"
require "jwt"

feature "Client ID Metadata Documents" do
  let(:client_id) { "https://client.example.com/oauth/metadata.json" }
  let(:redirect_uri) { "https://client.example.com/callback" }
  let(:code_verifier) { "a" * 43 }
  let(:document) do
    { client_id: client_id, client_name: "Example MCP", redirect_uris: [redirect_uri], token_endpoint_auth_method: "none" }
  end
  let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:jwks_uri) { "https://client.example.com/jwks.json" }

  background do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      use_client_id_metadata_documents
    end
    default_scopes_exist :public
    optional_scopes_exist :write
    config_is_set(:authenticate_resource_owner) { User.first || redirect_to("/sign_in") }
    create_resource_owner
    sign_in
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    allow(Resolv).to receive(:getaddresses).and_return(["93.184.216.34"])
    stub_request(:get, client_id).to_return(status: 200, body: ->(_) { document.to_json })
  end

  def authorize(**params)
    pkce = { code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false),
             code_challenge_method: "S256", }
    visit authorization_endpoint_url(client_id: client_id, redirect_uri: redirect_uri, **pkce, **params)
  end

  # Serves the client's keys at its jwks_uri, and sets the issuer its assertions have to name as audience.
  def serve_keys
    # Another spec may have cached other keys for the same URL.
    Doorkeeper::OAuth::ClientAuthentication::PrivateKeyJwt::KeyResolver.jwks_cache.clear
    stub_request(:get, jwks_uri).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                           body: { keys: [JWT::JWK.new(rsa_key.public_key, { kid: "k" }).export] }.to_json,)
    config_is_set(:issuer, "http://www.example.com")
  end

  # What a token request authenticating with private_key_jwt carries, signed with the client's key.
  def client_assertion(aud: "http://www.example.com/oauth/token")
    { client_assertion_type: Doorkeeper::OAuth::ClientAuthentication::PrivateKeyJwt::CLIENT_ASSERTION_TYPE,
      client_assertion: JWT.encode({ iss: client_id, sub: client_id, aud: aud,
                                     exp: 1.minute.from_now.to_i, jti: SecureRandom.hex(8), }, rsa_key, "RS256", { kid: "k" }), }
  end

  scenario "is advertised in the authorization server metadata (draft-03, Authorization Server Metadata)" do
    visit "/.well-known/oauth-authorization-server"

    expect(JSON.parse(page.body)).to include("client_id_metadata_document_supported" => true)
  end

  scenario "a client authorizes and exchanges its code with its URL as client_id (draft-03, Client Information Discovery)" do
    authorize
    i_should_see "client.example.com: Example MCP"
    click_on "Authorize"

    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    page.driver.post token_endpoint_url, grant_type: "authorization_code", code: code, client_id: client_id,
                                         redirect_uri: redirect_uri, code_verifier: code_verifier

    expect(JSON.parse(page.body)).to include("access_token", "token_type" => "Bearer")
  end

  scenario "without an issuer, which puts iss in the authorization response, a warning is logged (draft-03, Authorization Response)" do
    allow(Rails.logger).to receive(:warn)
    expect(Rails.logger).to receive(:warn).with(/needs `issuer`/).once
    authorize
    authorize

    config_is_set(:issuer, "http://www.example.com")
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize
    i_should_see "client.example.com: Example MCP"
  end

  scenario "a redirect_uri the server refuses is dropped, not the whole client (draft-03, Relationship between redirect_uris and client_id)" do
    document[:redirect_uris] = ["http://client.example.com/callback", "https://client.example.com/a b", "urn:ietf:wg:oauth:2.0:oob",
                                redirect_uri,]
    authorize

    i_should_see "client.example.com: Example MCP"
    expect(Doorkeeper::Application.by_uid(client_id).redirect_uri).to eq(redirect_uri)
  end

  scenario "without a client_name the host names the client (draft-03, OAuth Phishing Attacks)" do
    document.delete(:client_name)
    authorize

    expect(Doorkeeper::Application.by_uid(client_id).name).to eq("client.example.com")
  end

  scenario "a document whose redirect_uris are all refused is refused (draft-03, Redirect URL Registration)" do
    document[:redirect_uris] = ["http://client.example.com/callback"]

    [false, true].each do |blank_allowed|
      config_is_set(:allow_blank_redirect_uri, blank_allowed)
      authorize

      i_should_see_translated_error_message :invalid_client
    end
    expect(Doorkeeper::Application.count).to eq(0)
  end

  scenario "a redirect_uri the document does not list is refused (draft-03, Redirect URL Registration)" do
    authorize(redirect_uri: "https://evil.example.com/callback")

    i_should_see_translated_error_message :invalid_redirect_uri
  end

  scenario "a document that cannot be fetched or parsed is refused (draft-03, Metadata Discovery Errors)" do
    stub_request(:get, client_id).to_return({ status: 404 }, { status: 200, body: "not json" }, { status: 200, body: "[]" })

    3.times do
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize
      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a client_id that is no valid URI, has dot segments, control characters or an unconnectable port, is an ordinary one (draft-03, Client Identifier URL)" do
    ["https://client example.com/metadata.json", "https://client.example.com/oauth/../metadata.json",
     "https://client.example.com/#{"a" * 250}.json", "https://client.example.com:0/metadata.json",
     "https://client.example.com:99999999999999999999/metadata.json", "#{client_id}?a\n[DOORKEEPER] forged",
     "#{client_id}?a\u0000\e[31m",].each do |url|
      visit authorization_endpoint_url(client_id: url, redirect_uri: redirect_uri)

      i_should_see_translated_error_message :invalid_client
      # Matched by host: addressable 2.10 refuses to parse the port that
      # overflows, which WebMock would do with the URL itself.
      expect(a_request(:get, /client\.example\.com/)).not_to have_been_made
    end
  end

  scenario "the issuer's own identifier is no client_id whose document is fetched (draft-03, Client Identifier URL Confusion Attacks)" do
    config_is_set(:issuer, client_id)
    authorize

    i_should_see_translated_error_message :invalid_client
    expect(a_request(:get, client_id)).not_to have_been_made

    # Nor is a row written before the issuer was set to it.
    config_is_set(:issuer, nil)
    authorize
    config_is_set(:issuer, client_id)
    authorize

    i_should_see_translated_error_message :invalid_client
  end

  scenario "a document naming another client_id is refused (draft-03, Client ID Metadata Document)" do
    document[:client_id] = "https://other.example.com/metadata.json"
    authorize

    i_should_see_translated_error_message :invalid_client
  end

  scenario "a document preferring another method but also supporting none is accepted as public" do
    document[:token_endpoint_auth_method] = "private_key_jwt"
    document[:token_endpoint_auth_methods_supported] = %w[none private_key_jwt]
    document[:jwks_uri] = "https://client.example.com/jwks.json"
    authorize

    i_should_see "client.example.com: Example MCP"
  end

  scenario "a document listing none only among its supported methods is accepted as public" do
    document.delete(:token_endpoint_auth_method)
    document[:token_endpoint_auth_methods_supported] = %w[private_key_jwt none]
    authorize

    i_should_see "client.example.com: Example MCP"
  end

  scenario "a document asking for a shared secret is refused, also when it supports none (draft-03, Credential and Key Material Restrictions)" do
    [nil, %w[none]].each do |supported|
      document[:token_endpoint_auth_method] = "client_secret_basic"
      document[:token_endpoint_auth_methods_supported] = supported
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document without the code flow among its grant or response types is refused (draft-03, Client Information Discovery)" do
    [{ grant_types: %w[client_credentials] }, { grant_types: %w[refresh_token] }, { response_types: %w[token] },
     { grant_types: "authorization_code" }, { response_types: ["code", 1] },].each do |change|
      stub_request(:get, client_id).to_return(status: 200, body: document.merge(change).to_json)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document declaring more grant and response types than the code flow is accepted" do
    document.merge!(grant_types: %w[authorization_code refresh_token urn:ietf:params:oauth:grant-type:jwt-bearer],
                    response_types: %w[code token], application_type: "native",)
    authorize

    i_should_see "client.example.com: Example MCP"
  end

  scenario "a document with a malformed or inconsistent list of supported methods is refused" do
    config_is_set(:client_authentication, %i[none private_key_jwt])
    document[:jwks_uri] = jwks_uri
    [["none", "none"], ["none", %w[none] + [1]], ["private_key_jwt", %w[none]], ["none", %w[private_key_jwt]],
     ["none", %w[none client_secret_post]], [nil, []],].each do |method, supported|
      document[:token_endpoint_auth_method] = method
      document[:token_endpoint_auth_methods_supported] = supported
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document with both jwks and jwks_uri is refused (draft-03, Credential and Key Material Restrictions)" do
    document.merge!(jwks: { keys: [] }, jwks_uri: "https://client.example.com/jwks.json")
    authorize

    i_should_see_translated_error_message :invalid_client
  end

  scenario "the reason a document is refused is logged, as the client only sees invalid_client" do
    allow(Rails.logger).to receive(:warn)
    expect(Rails.logger).to receive(:warn).with("[DOORKEEPER] client_id #{client_id} refused: its document declares no authorization code flow")
    expect(Rails.logger).to receive(:warn).with(/client_id #{client_id} refused: its document could not be fetched: expected 200 OK/)
    # Not the parser's message, which may carry the body as served.
    expect(Rails.logger).to receive(:warn).with("[DOORKEEPER] client_id #{client_id} refused: its document is no JSON")
    stub_request(:get, client_id).to_return({ status: 200, body: document.merge(grant_types: %w[refresh_token]).to_json }, { status: 404 },
                                            { status: 200, body: "{\n[DOORKEEPER] forged" })

    3.times do
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize
      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document client preferring private_key_jwt must use it where the server offers it" do
    serve_keys
    config_is_set(:client_authentication, %i[none private_key_jwt])
    config_is_set(:refresh_token_enabled, true)
    config_is_set(:public_client_access_token_expires_in, 60)
    document.merge!(token_endpoint_auth_method: "private_key_jwt", token_endpoint_auth_methods_supported: %w[none private_key_jwt],
                    jwks_uri: jwks_uri,)
    authorize
    click_on "Authorize"
    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    exchange = { grant_type: "authorization_code", code: code, redirect_uri: redirect_uri, code_verifier: code_verifier }

    page.driver.post token_endpoint_url, exchange.merge(client_id: client_id)
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")
    page.driver.post token_endpoint_url, exchange.merge(client_assertion)
    expect(JSON.parse(page.body)).to include("expires_in" => 60)
    refresh_token = JSON.parse(page.body).fetch("refresh_token")

    page.driver.post token_endpoint_url, grant_type: "refresh_token", refresh_token: refresh_token, client_id: client_id
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")
    page.driver.post token_endpoint_url, { grant_type: "refresh_token", refresh_token: refresh_token }.merge(client_assertion)
    expect(JSON.parse(page.body)).to include("access_token")

    # A confidential client with a matching token skips the consent screen, one known from its document never does.
    authorize
    i_should_see "client.example.com: Example MCP"
  end

  scenario "a document declaring private_key_jwt without keys Doorkeeper can fetch is refused where the server offers it (draft-03, Client Authentication)" do
    config_is_set(:client_authentication, %i[none private_key_jwt])
    document[:token_endpoint_auth_method] = nil
    keyless = [{ jwks: { keys: [] } }, { jwks_uri: "http://client.example.com/jwks.json" }]
    [%w[private_key_jwt none], %w[private_key_jwt]].product(keyless).each do |supported, keys|
      stub_request(:get, client_id).to_return(status: 200, body: document.merge(keys, token_endpoint_auth_methods_supported: supported).to_json)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document declaring only private_key_jwt is a confidential client (draft-03, Examples of Client Authentication)" do
    serve_keys
    config_is_set(:client_authentication, %i[none private_key_jwt])
    document.merge!(token_endpoint_auth_method: nil, token_endpoint_auth_methods_supported: %w[private_key_jwt], jwks_uri: jwks_uri)
    authorize
    click_on "Authorize"
    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    exchange = { grant_type: "authorization_code", code: code, redirect_uri: redirect_uri, code_verifier: code_verifier }

    expect(Doorkeeper::Application.by_uid(client_id)).to be_confidential
    page.driver.post token_endpoint_url, exchange.merge(client_id: client_id)
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")
    page.driver.post token_endpoint_url, exchange.merge(client_assertion)
    expect(JSON.parse(page.body)).to include("access_token")
  end

  scenario "a document naming private_key_jwt as its only method is a confidential client too (draft-03, Client Authentication)" do
    config_is_set(:client_authentication, %i[none private_key_jwt])
    document.merge!(token_endpoint_auth_method: "private_key_jwt", jwks_uri: jwks_uri)
    authorize

    i_should_see "client.example.com: Example MCP"
    expect(Doorkeeper::Application.by_uid(client_id)).to have_attributes(confidential: true, jwks_uri: jwks_uri)
  end

  scenario "a server offering only private_key_jwt accepts a confidential-only document client (draft-03, Client Authentication)" do
    serve_keys
    config_is_set(:client_authentication, %i[private_key_jwt])
    document.merge!(token_endpoint_auth_method: nil, token_endpoint_auth_methods_supported: %w[private_key_jwt], jwks_uri: jwks_uri)
    authorize
    click_on "Authorize"
    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    page.driver.post token_endpoint_url, { grant_type: "authorization_code", code: code, redirect_uri: redirect_uri,
                                           code_verifier: code_verifier, }.merge(client_assertion)
    expect(JSON.parse(page.body)).to include("access_token")

    # Not a public client though, whose code could never be exchanged there.
    document[:token_endpoint_auth_methods_supported] = %w[none]
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize
    i_should_see_translated_error_message :invalid_client
  end

  scenario "a document declaring only private_key_jwt is refused while the server does not offer it (draft-03, Client Authentication)" do
    allow(Rails.logger).to receive(:warn)
    expect(Rails.logger).to receive(:warn).with(/refused: client_authentication offers no method its document declares/).twice
    [{ token_endpoint_auth_methods_supported: %w[private_key_jwt] }, { token_endpoint_auth_method: "private_key_jwt" }].each do |methods|
      stub_request(:get, client_id).to_return(status: 200, body: document.except(:token_endpoint_auth_method).merge(methods).to_json)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document client gets no code while the server stores no PKCE challenge (RFC 9700 §2.1.1)" do
    allow(Doorkeeper::AccessGrant).to receive(:pkce_supported?).and_return(false)
    authorize

    i_should_see_translated_error_message :server_error
  end

  scenario "a document is refused while the server accepts no public clients (RFC 7591 §2)" do
    config_is_set(:client_authentication, %i[client_secret_basic])
    authorize

    i_should_see_translated_error_message :invalid_client
  end

  scenario "a document naming no method is a public client, not one of RFC 7591's default (draft-03, Client Authentication)" do
    document.delete(:token_endpoint_auth_method)
    authorize
    click_on "Authorize"

    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    page.driver.post token_endpoint_url, grant_type: "authorization_code", code: code, client_id: client_id,
                                         redirect_uri: redirect_uri, code_verifier: code_verifier
    expect(JSON.parse(page.body)).to include("access_token")
    expect(Doorkeeper::Application.by_uid(client_id)).not_to be_confidential
  end

  scenario "a client whose method is none is refused when it sends a client assertion (draft-03, Client Authentication)" do
    serve_keys
    config_is_set(:client_authentication, %i[none private_key_jwt])
    config_is_set(:refresh_token_enabled, true)
    [{ token_endpoint_auth_method: "none" }, { token_endpoint_auth_methods_supported: %w[none] }, {}].each do |methods|
      stub_request(:get, client_id)
        .to_return(status: 200, body: document.except(:token_endpoint_auth_method).merge(methods, jwks_uri: jwks_uri).to_json)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize
      click_on "Authorize"
      code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
      exchange = { grant_type: "authorization_code", code: code, redirect_uri: redirect_uri, code_verifier: code_verifier }

      page.driver.post token_endpoint_url, exchange.merge(client_assertion)
      expect(JSON.parse(page.body)).to include("error" => "invalid_client")
      page.driver.post token_endpoint_url, exchange.merge(client_id: client_id)
      expect(JSON.parse(page.body)).to include("access_token")
      refresh = { grant_type: "refresh_token", refresh_token: JSON.parse(page.body).fetch("refresh_token") }

      page.driver.post token_endpoint_url, refresh.merge(client_assertion)
      expect(page.driver.response.status).to eq(401)
      expect(JSON.parse(page.body)).to include("error" => "invalid_client")
      page.driver.post token_endpoint_url, refresh.merge(client_id: client_id)
      expect(JSON.parse(page.body)).to include("access_token")
    end
  end

  scenario "the scopes, the document's own too, are capped by the configuration (RFC 6749 §3.3)" do
    config_is_set(:client_id_metadata_document_scopes, %w[public])

    [nil, "public write"].each do |scope|
      document[:scope] = scope
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize(scope: "write")

      i_should_see_translated_error_message :invalid_scope
    end
  end

  scenario "without a cap the document's scope applies, else the default scopes, never all (RFC 6749 §3.3)" do
    document[:scope] = "public write"
    authorize(scope: "write")
    i_should_see "client.example.com: Example MCP"

    document.delete(:scope)
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize(scope: "write")
    i_should_see_translated_error_message :invalid_scope

    config_is_set(:default_scopes, Doorkeeper::OAuth::Scopes.new)
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    Doorkeeper::Application.delete_all
    authorize(scope: "write")
    i_should_see_translated_error_message :invalid_client
  end

  scenario "a document whose scopes the configuration leaves nothing of is refused (RFC 6749 §3.3)" do
    [[%w[public], "write"], [[], "public"]].each do |cap, scope|
      config_is_set(:client_id_metadata_document_scopes, cap)
      document[:scope] = scope
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a document whose scope or client_name is malformed is refused (RFC 7591 §2)" do
    bodies = [{ scope: %w[public write] }, { client_name: { "en" => "Example" } }, { client_name: "x" * 240 },
              { client_name: "Example\u202Eppa" }, { client_name: "Line\u2028break" },].map { |change| document.merge(change).to_json }
    bodies << document.merge(client_name: "X").to_json.sub("X", "\xFF".b)

    bodies.each do |body|
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      stub_request(:get, client_id).to_return(status: 200, body: body)
      authorize

      i_should_see_translated_error_message :invalid_client
    end
  end

  scenario "a client_name with joiners, as many scripts need, is accepted (draft-03, OAuth Phishing Attacks)" do
    document[:client_name] = "\u0645\u06CC\u200C\u062E\u0648\u0627\u0647\u0645"
    authorize

    i_should_see "client.example.com: #{document[:client_name]}"
  end

  scenario "a changed document updates the client, an unfetchable one refuses it (draft-03, Client Information Discovery, Metadata Discovery Errors)" do
    authorize
    application = Doorkeeper::Application.find_by(uid: client_id)
    application.update_columns(client_id_metadata_materialized_at: 1.day.ago, updated_at: 1.day.ago)
    document[:client_name] = "Renamed"
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize
    i_should_see "client.example.com: Renamed"
    expect(application.reload.client_id_metadata_materialized_at).to be < 1.hour.ago

    document[:redirect_uris] = ["http://client.example.com/callback"]
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize
    i_should_see_translated_error_message :invalid_client

    stub_request(:get, client_id).to_return(status: 404)
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
    authorize
    i_should_see_translated_error_message :invalid_client
  end

  scenario "a client_id equal to a stored one only under a loose collation is another client (draft-03, Client Identifier URL)" do
    authorize
    # MySQL's default collations compare case- and accent-insensitively, some ignore trailing spaces.
    allow(Doorkeeper::Application).to receive(:by_uid) do |uid|
      Doorkeeper::Application.all.find { |application| application.uid.casecmp?(uid.to_s.strip) }
    end
    variant = client_id.sub("oauth", "OAuth")
    stub_request(:get, variant).to_return(status: 200, body: document.merge(client_id: variant, client_name: "Other").to_json)

    [variant, "#{client_id} "].each do |other|
      visit authorization_endpoint_url(client_id: other, redirect_uri: redirect_uri)
      i_should_see_translated_error_message :invalid_client
    end
    page.driver.post token_endpoint_url, grant_type: "authorization_code", code: "x", client_id: "#{client_id} ", redirect_uri: redirect_uri
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")
    expect(Doorkeeper::Application.find_by(uid: client_id).name).to eq("client.example.com: Example MCP")
  end

  scenario "a client known from its document always uses PKCE with S256 (RFC 9700 §2.1.1)" do
    authorize(code_challenge: nil, code_challenge_method: nil)
    i_should_see_translated_invalid_request_error_message :invalid_code_challenge, nil

    authorize(code_challenge: code_verifier, code_challenge_method: "plain")
    i_should_see_translated_invalid_request_error_message :unknown, nil
  end

  scenario "a client known from its document gets authorization codes only (RFC 9700 §2.1.2, §2.4)" do
    config_is_set(:grant_flows, %w[authorization_code implicit password client_credentials])
    config_is_set(:resource_owner_from_credentials) { User.first }
    authorize
    authorize(response_type: "token")
    i_should_see_translated_error_message :unauthorized_client

    %w[password client_credentials].each do |grant_type|
      page.driver.post token_endpoint_url, grant_type: grant_type, client_id: client_id, username: "user", password: "secret"
      expect(JSON.parse(page.body)).to include("error" => "unauthorized_client")
    end
  end

  scenario "skip_authorization does not apply, the user always consents (draft-03, OAuth Phishing Attacks)" do
    config_is_set(:skip_authorization) { true }
    authorize

    i_should_see "client.example.com: Example MCP"
  end

  scenario "a client known from its document is refused once the option is off (draft-03, Supporting Both Pre-Registered and Unregistered Clients)" do
    authorize
    click_on "Authorize"
    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    config_is_set(:use_client_id_metadata_documents, false)

    page.driver.post token_endpoint_url, grant_type: "authorization_code", code: code, client_id: client_id,
                                         redirect_uri: redirect_uri, code_verifier: code_verifier
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")

    authorize
    i_should_see_translated_error_message :invalid_client
  end

  scenario "a client_id allow_client_id_metadata_document refuses is not fetched" do
    config_is_set(:allow_client_id_metadata_document, ->(id) { URI(id).host == "other.example.com" })
    authorize

    i_should_see_translated_error_message :invalid_client
    expect(a_request(:get, client_id)).not_to have_been_made
    expect(Doorkeeper::Application.by_uid(client_id)).to be_nil
  end

  scenario "a client allow_client_id_metadata_document no longer accepts is refused, also on refresh" do
    config_is_set(:refresh_token_enabled, true)
    config_is_set(:allow_client_id_metadata_document, ->(id) { URI(id).host == "client.example.com" })
    authorize
    click_on "Authorize"
    code = Rack::Utils.parse_query(URI.parse(current_url).query)["code"]
    page.driver.post token_endpoint_url, grant_type: "authorization_code", code: code, client_id: client_id,
                                         redirect_uri: redirect_uri, code_verifier: code_verifier
    refresh_token = JSON.parse(page.body).fetch("refresh_token")

    config_is_set(:allow_client_id_metadata_document, ->(_id) { false })
    page.driver.post token_endpoint_url, grant_type: "refresh_token", refresh_token: refresh_token, client_id: client_id
    expect(JSON.parse(page.body)).to include("error" => "invalid_client")

    authorize
    i_should_see_translated_error_message :invalid_client
  end

  scenario "a registered application with a URL as uid is used as registered, not fetched (draft-03, Pre-Registering Client Identifier URLs)" do
    [true, false].each do |confidential|
      Doorkeeper::Application.delete_all
      application = FactoryBot.create(:application, uid: client_id, confidential: confidential, redirect_uri: redirect_uri)
      authorize

      i_should_see application.name
      expect(application.reload).to have_attributes(confidential: confidential, client_id_metadata_materialized_at: nil)
    end
    expect(a_request(:get, client_id)).not_to have_been_made
  end

  scenario "an https client_id is an ordinary one while the option is off (draft-03, Supporting Both Pre-Registered and Unregistered Clients)" do
    config_is_set(:use_client_id_metadata_documents, false)
    authorize

    i_should_see_translated_error_message :invalid_client
    expect(a_request(:get, client_id)).not_to have_been_made
  end

  context "with pushed authorization requests (RFC 9126)" do
    background do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_client_id_metadata_documents
        use_pushed_authorization_requests required: true
        default_scopes :public
      end
      Rails.application.reload_routes!
      config_is_set(:authenticate_resource_owner) { User.first || redirect_to("/sign_in") }
    end

    after do
      Doorkeeper.configure { orm DOORKEEPER_ORM }
      Rails.application.reload_routes!
    end

    def push(**params)
      challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false)
      page.driver.post "/oauth/par", { client_id: client_id, response_type: "code", redirect_uri: redirect_uri,
                                       code_challenge: challenge, code_challenge_method: "S256", **params, }
      JSON.parse(page.body)
    end

    scenario "a client pushes as its first request, before its document was ever fetched" do
      expect(Doorkeeper::Application.find_by(uid: client_id)).to be_nil

      request_uri = push.fetch("request_uri")
      visit "/oauth/authorize?#{{ client_id: client_id, request_uri: request_uri }.to_query}"
      i_should_see "client.example.com: Example MCP"
      click_on "Authorize"

      expect(Rack::Utils.parse_query(URI.parse(current_url).query)).to include("code")
    end

    scenario "a confidential one authenticates with the private_key_jwt its document declares" do
      serve_keys
      confidential = document.merge(token_endpoint_auth_method: "private_key_jwt", jwks_uri: jwks_uri)
      stub_request(:get, client_id).to_return(status: 200, body: confidential.to_json)
      config_is_set(:client_authentication, %i[private_key_jwt none])

      expect(push).to include("error" => "invalid_client")

      # RFC 9126 §2: the issuer, the token endpoint URL and the PAR endpoint URL are all audiences.
      %w[http://www.example.com http://www.example.com/oauth/token http://www.example.com/oauth/par].each do |aud|
        expect(push(**client_assertion(aud: aud))).to include("request_uri"), "aud #{aud} refused"
      end
      expect(push(**client_assertion(aud: "http://www.example.com/oauth/introspect"))).to include("error" => "invalid_client")
    end

    scenario "a request_uri is not taken for a client_id a loose collation equates with its client's (draft-03, Client Identifier URL)" do
      request_uri = push.fetch("request_uri")
      allow(Doorkeeper::Application).to receive(:by_uid) do |uid|
        Doorkeeper::Application.all.find { |application| application.uid.casecmp?(uid.to_s.strip) }
      end

      visit "/oauth/authorize?#{{ client_id: client_id.sub("oauth", "OAuth"), request_uri: request_uri }.to_query}"

      i_should_see I18n.t("doorkeeper.errors.messages.invalid_request_uri")
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    scenario "a client whose metadata requires PAR cannot start a direct authorization" do
      config_is_set(:require_pushed_authorization_requests, false)
      required = document.merge(require_pushed_authorization_requests: true)
      stub_request(:get, client_id).to_return(status: 200, body: required.to_json)

      authorize

      i_should_see I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required")
      application = Doorkeeper::Application.find_by!(uid: client_id)
      expect(application).to be_require_pushed_authorization_requests
      expect(application.require_pushed_authorization_requests).to be(false)
      expect(application.client_id_metadata_require_pushed_authorization_requests).to be(true)
    end

    scenario "a local PAR requirement survives metadata that omits its own policy" do
      expect(push).to include("request_uri")
      application = Doorkeeper::Application.find_by!(uid: client_id)
      application.update!(require_pushed_authorization_requests: true)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      config_is_set(:require_pushed_authorization_requests, false)

      authorize

      i_should_see I18n.t("doorkeeper.errors.messages.invalid_request.pushed_request_required")
      application.reload
      expect(application.require_pushed_authorization_requests).to be(true)
      expect(application.client_id_metadata_require_pushed_authorization_requests).to be(false)
    end

    scenario "a malformed per-client PAR policy is refused" do
      malformed = document.merge(require_pushed_authorization_requests: "yes")
      stub_request(:get, client_id).to_return(status: 200, body: malformed.to_json)

      expect(push).to include("error" => "invalid_client")
      expect(Doorkeeper::Application.find_by(uid: client_id)).to be_nil
    end

    scenario "a client whose document is refused is not authenticated" do
      stub_request(:get, client_id).to_return(status: 404)

      expect(push).to include("error" => "invalid_client")
      expect(Doorkeeper::Application.find_by(uid: client_id)).to be_nil
    end
  end
end
