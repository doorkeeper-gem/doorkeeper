# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Token endpoint" do
  before do
    client_exists
    create_resource_owner
    authorization_code_exists application: @client,
                              scopes: "public",
                              resource_owner_id: @resource_owner.id,
                              resource_owner_type: @resource_owner.class.name
  end

  it "respond with correct headers" do
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)

    expect(headers["Cache-Control"]).to be_in(["no-store", "no-cache, no-store", "private, no-store"])
    expect(headers["Content-Type"]).to eq("application/json; charset=utf-8")
    expect(headers["Pragma"]).to eq("no-cache")
  end

  it "accepts client credentials with basic auth header" do
    post token_endpoint_url,
         params: token_endpoint_params(
           code: @authorization.token,
           redirect_uri: @client.redirect_uri,
         ),
         headers: { "HTTP_AUTHORIZATION" => basic_auth_header_for_client(@client) }

    expect(json_response).to include("access_token" => Doorkeeper::AccessToken.first.token)
  end

  it "keeps invalid_client when a confidential client omits authentication" do
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, redirect_uri: @client.redirect_uri)

    expect(response).to have_http_status(:unauthorized)
    expect(json_response["error"]).to eq("invalid_client")
  end

  it "returns invalid_client when an unauthenticated request supplies an unknown code" do
    post token_endpoint_url, params: token_endpoint_params(code: "unknown", redirect_uri: @client.redirect_uri)

    expect(response).to have_http_status(:unauthorized)
    expect(json_response["error"]).to eq("invalid_client")
  end

  it "returns invalid_client when the code's application no longer exists" do
    @client.delete # Leave the grant in place without running dependent callbacks.

    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, redirect_uri: @authorization.redirect_uri)

    expect(response).to have_http_status(:unauthorized)
    expect(json_response["error"]).to eq("invalid_client")
  end

  describe "exchanging an authorization code issued to a public client" do
    let(:params) { token_endpoint_params(code: @authorization.token, redirect_uri: @client.redirect_uri) }

    before { @client.update!(confidential: false) }

    it "reports a missing client_id and leaves the code available for a corrected request" do
      expect do
        post token_endpoint_url, params: params
      end.not_to change(Doorkeeper::AccessToken, :count)

      expect(response).to have_http_status(:bad_request)
      expect(json_response).to include(
        "error" => "invalid_request",
        "error_description" => translated_invalid_request_error_message(:missing_param, :client_id),
      )

      post token_endpoint_url, params: params.merge(client_id: @client.uid)
      expect(response).to have_http_status(:ok)
    end

    it "treats an empty client_id as omitted" do
      post token_endpoint_url, params: params.merge(client_id: "")

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request")
    end

    it "keeps invalid_client when the none authentication method is disabled" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_authentication [:client_secret_basic]
      end

      post token_endpoint_url, params: params

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq("invalid_client")
    end

    [:client_secret, :client_assertion].each do |field|
      it "keeps invalid_client when the body carries #{field} without a client_id" do
        post token_endpoint_url, params: params.merge(field => "value")

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["error"]).to eq("invalid_client")
      end
    end

    %i[client_id client_secret client_assertion].each do |field|
      it "reports a missing client_id when only the query string contains #{field}" do
        post "#{token_endpoint_url}?#{field}=value", params: params

        expect(response).to have_http_status(:bad_request)
        expect(json_response).to include(
          "error" => "invalid_request",
          "error_description" => translated_invalid_request_error_message(:missing_param, :client_id),
        )
      end
    end

    it "reports a missing client_id with a Bearer token authorizing the endpoint" do
      post token_endpoint_url, params: params, headers: { "HTTP_AUTHORIZATION" => "Bearer endpoint-token" }

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq("invalid_request")
    end

    it "keeps invalid_client for a Bearer header without a token" do
      post token_endpoint_url, params: params, headers: { "HTTP_AUTHORIZATION" => "Bearer " }

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq("invalid_client")
    end

    it "accepts a client_id supplied by a legacy credential extractor" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        client_credentials :from_params, ->(request) { [request.get_header("HTTP_X_CLIENT_ID"), nil] }
      end

      post token_endpoint_url, params: params, headers: { "HTTP_X_CLIENT_ID" => @client.uid }

      expect(response).to have_http_status(:ok)
    end

    it "keeps invalid_client for an unknown client_id" do
      post token_endpoint_url, params: params.merge(client_id: "unknown")

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq("invalid_client")
    end

    it "keeps the Basic challenge when HTTP Basic authentication fails" do
      credentials = ActionController::HttpAuthentication::Basic.encode_credentials(@client.uid, "wrong")
      post token_endpoint_url, params: params, headers: { "HTTP_AUTHORIZATION" => credentials }

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq("invalid_client")
      expect(response.headers["WWW-Authenticate"]).to start_with("Basic ")
    end
  end

  it "does not read client credentials from the query string (RFC 6749 §2.3.1)" do
    query = build_query(client_id: @client.uid, client_secret: @client.secret)

    post "#{token_endpoint_url}?#{query}",
         params: token_endpoint_params(
           code: @authorization.token,
           redirect_uri: @client.redirect_uri,
         )

    expect(response).to have_http_status(:unauthorized)
    expect(json_response).to include("error" => "invalid_client")
    expect(Doorkeeper::AccessToken.count).to be_zero
  end

  it "returns null for expires_in when a permanent token is set" do
    config_is_set(:access_token_expires_in, nil)

    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client)

    expect(json_response).to include("access_token" => Doorkeeper::AccessToken.first.token)
    expect(json_response).not_to include("expires_in")
  end

  # RFC 6749 §§3.2 and 11.2.2: state belongs to the authorization endpoint.
  [
    [{}, "invalid_request"],
    [{ grant_type: "authorization_code" }, "invalid_request"],
    [{ grant_type: "unknown" }, "unsupported_grant_type"],
  ].each do |params, error|
    it "ignores state when #{params.inspect} raises #{error}" do
      post token_endpoint_url, params: params.merge(state: "return-this")

      expect(response).to have_http_status(:bad_request)
      expect(json_response["error"]).to eq(error)
      expect(json_response).not_to have_key("state")
    end
  end

  it "returns unsupported_grant_type for invalid grant_type param" do
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client, grant_type: "nothing")

    expect(json_response).to match(
      "error" => "unsupported_grant_type",
      "error_description" => translated_error_message("unsupported_grant_type"),
    )
  end

  it "returns unsupported_grant_type for disabled grant flows" do
    config_is_set(:grant_flows, ["implicit"])
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client, grant_type: "authorization_code")

    expect(json_response).to match(
      "error" => "unsupported_grant_type",
      "error_description" => translated_error_message("unsupported_grant_type"),
    )
  end

  it "returns unsupported_grant_type when refresh_token is not in use" do
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client, grant_type: "refresh_token")

    expect(json_response).to match(
      "error" => "unsupported_grant_type",
      "error_description" => translated_error_message("unsupported_grant_type"),
    )
  end

  it "returns invalid_request if grant_type is missing" do
    post token_endpoint_url, params: token_endpoint_params(code: @authorization.token, client: @client, grant_type: "")

    expect(json_response).to match(
      "error" => "invalid_request",
      "error_description" => translated_invalid_request_error_message(:missing_param, :grant_type),
    )
  end
end
