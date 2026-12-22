# frozen_string_literal: true

module Doorkeeper
  module Models
    module ResourceOwnerable
      extend ActiveSupport::Concern

      module ClassMethods
        # Searches for record by Resource Owner considering Doorkeeper
        # configuration for resource owner association.
        #
        # @param resource_owner [ActiveRecord::Base, Integer]
        #   resource owner
        #
        # @return [Doorkeeper::AccessGrant, Doorkeeper::AccessToken]
        #   collection of records
        #
        def by_resource_owner(resource_owner)
          if Doorkeeper.configuration.polymorphic_resource_owner?
            where(resource_owner: resource_owner)
          else
            where(resource_owner_id: resource_owner_id_for(resource_owner))
          end
        end

        protected

        # Backward compatible way to retrieve resource owner itself (if
        # polymorphic association enabled) or just it's ID.
        #
        # The ID is the owner's own +id+ whenever it has one, and the owner
        # itself otherwise (a bare ID). An owner need not be a record to
        # have one: the authorization code flow stores +resource_owner.id+
        # for any object, so an object that answers +id+ without being a
        # record (no +to_key+) is stored and looked up by that same ID here,
        # rather than handed to the column as it is, which stores no owner.
        # A model that answers +to_key+ is still asked for its +id+ even when
        # it has none, so that it raises rather than being stored as a bare
        # ID with no owner.
        #
        # @param resource_owner [#id, Integer]
        #   resource owner
        #
        # @return [ActiveRecord::Base, Integer]
        #   instance of Resource Owner or it's ID
        #
        def resource_owner_id_for(resource_owner)
          if resource_owner.respond_to?(:id) || resource_owner.respond_to?(:to_key)
            resource_owner.id
          else
            resource_owner
          end
        end
      end
    end
  end
end
