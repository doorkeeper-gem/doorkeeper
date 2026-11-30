# frozen_string_literal: true

require "rails/generators"
require "rails/generators/active_record"

module Doorkeeper
  # Generates migration with the table of pushed authorization requests (RFC 9126).
  #
  class PushedAuthorizationRequestsGenerator < ::Rails::Generators::Base
    include ::Rails::Generators::Migration
    source_root File.expand_path("templates", __dir__)
    desc "Add pushed authorization requests support (RFC 9126) to Doorkeeper."

    def pushed_authorization_requests
      migration_template(
        "create_pushed_authorization_requests_migration.rb.erb",
        "db/migrate/create_pushed_authorization_requests.rb",
        migration_version: migration_version,
      )
    end

    def self.next_migration_number(dirname)
      ActiveRecord::Generators::Base.next_migration_number(dirname)
    end

    private

    def migration_version
      "[#{ActiveRecord::VERSION::MAJOR}.#{ActiveRecord::VERSION::MINOR}]"
    end
  end
end
