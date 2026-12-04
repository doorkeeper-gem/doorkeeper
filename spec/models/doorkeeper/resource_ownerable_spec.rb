# frozen_string_literal: true

require "spec_helper"

# A resource owner is stored and looked up by its ID. `resource_owner_authenticator`
# may answer a record, a bare ID, or an object of the host application's own
# that has an `id` without being a record (it does not respond to `to_key`).
RSpec.describe Doorkeeper::Models::ResourceOwnerable do
  let(:application) { FactoryBot.create(:application) }
  let(:user) { FactoryBot.create(:resource_owner) }
  let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public") }

  let(:non_record_owner) do
    Class.new do
      attr_reader :id

      def initialize(id)
        @id = id
      end
    end.new(user.id)
  end

  before do
    default_scopes_exist :public
  end

  {
    "a record" => -> { user },
    "a bare id" => -> { user.id },
    "an object with an id that is not a record" => -> { non_record_owner },
  }.each do |description, owner|
    context "when the resource owner is #{description}" do
      let(:resource_owner) { instance_exec(&owner) }

      it "stores the owner's id on the access token" do
        token = Doorkeeper::AccessToken.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
        )

        expect(token.reload.resource_owner_id).to eq(user.id)
      end

      it "finds the owner's access tokens, and none that have no owner" do
        owned = FactoryBot.create(:access_token, application: application, resource_owner_id: user.id)
        ownerless = FactoryBot.create(:access_token, application: application, resource_owner_id: nil)

        found = Doorkeeper::AccessToken.by_resource_owner(resource_owner)

        expect(found).to include(owned)
        expect(found).not_to include(ownerless)
      end

      it "finds the owner's access grants" do
        grant = FactoryBot.create(:access_grant, application: application, resource_owner_id: user.id)

        expect(Doorkeeper::AccessGrant.by_resource_owner(resource_owner)).to include(grant)
      end
    end
  end

  # An ActiveModel object with no `id` attribute answers `to_key` but not `id`.
  # It has no ID to store, so it must not be handed to the column as a bare ID
  # (which would store a token with no resource owner).
  context "when the resource owner is an ActiveModel object without an id" do
    let(:resource_owner) do
      Class.new do
        include ActiveModel::Model

        def self.name
          "OwnerWithoutId"
        end
      end.new
    end

    it "raises instead of storing an access token with no resource owner" do
      expect do
        Doorkeeper::AccessToken.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
        )
      end.to raise_error(NoMethodError, /\bid\b/)

      expect(Doorkeeper::AccessToken.where(application: application, resource_owner_id: nil)).to be_empty
    end
  end
end
