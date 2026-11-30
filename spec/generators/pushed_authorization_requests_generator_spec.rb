# frozen_string_literal: true

require "spec_helper"
require "generators/doorkeeper/pushed_authorization_requests_generator"

RSpec.describe Doorkeeper::PushedAuthorizationRequestsGenerator do
  include GeneratorSpec::TestCase

  tests described_class
  destination ::File.expand_path("tmp/dummy", __dir__)

  describe "after running the generator" do
    before do
      prepare_destination
    end

    it "creates a migration with a version specifier" do
      stub_const("ActiveRecord::VERSION::MAJOR", 7)
      stub_const("ActiveRecord::VERSION::MINOR", 1)

      run_generator

      assert_migration "db/migrate/create_pushed_authorization_requests.rb" do |migration|
        assert migration.include?("ActiveRecord::Migration[7.1]\n")
        assert migration.include?("create_table :oauth_pushed_authorization_requests")
        assert migration.include?("add_column :oauth_applications, :require_pushed_authorization_requests, :boolean")
        assert migration.include?("add_column :oauth_applications, :client_id_metadata_require_pushed_authorization_requests")
      end
    end
  end
end
