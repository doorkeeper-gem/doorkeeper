# frozen_string_literal: true

module Doorkeeper
  module AccessTokenMixin
    extend ActiveSupport::Concern

    include OAuth::Helpers
    include Models::Expirable
    include Models::Reusable
    include Models::Revocable
    include Models::Accessible
    include Models::Orderable
    include Models::SecretStorable
    include Models::Scopes
    include Models::ResourceOwnerable
    include Models::ExpirationTimeSqlMath
    include Models::Concerns::WriteToPrimary

    module ClassMethods
      # Returns an instance of the Doorkeeper::AccessToken with
      # specific plain text token value.
      #
      # @param token [#to_s]
      #   Plain text token value (any object that responds to `#to_s`)
      #
      # @return [Doorkeeper::AccessToken, nil] AccessToken object or nil
      #   if there is no record with such token
      #
      def by_token(token)
        find_by_plaintext_token(:token, token)
      end

      # Returns an instance of the Doorkeeper::AccessToken
      # with specific token value.
      #
      # @param refresh_token [#to_s]
      #   refresh token value (any object that responds to `#to_s`)
      #
      # @return [Doorkeeper::AccessToken, nil] AccessToken object or nil
      #   if there is no record with such refresh token
      #
      def by_refresh_token(refresh_token)
        find_by_plaintext_token(:refresh_token, refresh_token)
      end

      # Returns an instance of the Doorkeeper::AccessToken
      # found by previous refresh token. Keep in mind that value
      # of the previous_refresh_token isn't encrypted using
      # secrets strategy.
      #
      # @param previous_refresh_token [#to_s]
      #   previous refresh token value (any object that responds to `#to_s`)
      #
      # @return [Doorkeeper::AccessToken, nil] AccessToken object or nil
      #   if there is no record with such refresh token
      #
      def by_previous_refresh_token(previous_refresh_token)
        find_by(refresh_token: previous_refresh_token)
      end

      # Whether the refresh token of +access_token+ was exchanged longer ago
      # than +refresh_token_transition_period+ allows, while the token it was
      # exchanged for is still unused (its first use revokes the refresh
      # token): presenting it again counts as reuse.
      #
      # Read on the primary, which records the exchanges: a lagging read
      # replica may not have the successor yet. The cutoff is an Arel `lt`,
      # as in `StaleRecordsCleaner`, rather than a beginless range, which
      # Rails 6.0 turns into a condition no row meets.
      #
      # @param access_token [Doorkeeper::AccessToken]
      #
      # @return [Boolean]
      #
      def refresh_token_transition_over?(access_token)
        period = Doorkeeper.config.refresh_token_transition_period
        return false if period.nil? || access_token.refresh_token.blank? || !refresh_token_revoked_on_use?

        with_primary_role do
          where(previous_refresh_token: access_token.refresh_token.to_s)
            .where(arel_table[:created_at].lt(Time.now.utc - period))
            .exists?
        end
      end

      # Upgrades a refresh token found through the fallback strategy (see
      # `SecretStorable`) together with the +previous_refresh_token+ of the
      # tokens it was exchanged for, which hold its stored value: left at the
      # old value, they would no longer find it, and the first use of such a
      # token would leave it unrevoked (see `#revoke_previous_refresh_token!`).
      #
      # A blank stored value is no refresh token: tokens without a
      # predecessor hold a blank +previous_refresh_token+ too.
      def upgrade_fallback_value(instance, attr, plain_secret)
        return super unless attr == :refresh_token

        matched = instance.refresh_token
        return super if matched.blank? || !refresh_token_revoked_on_use?

        with_primary_role do
          # A savepoint of its own, so that a failing successor update rolls
          # back the upgrade too inside a surrounding transaction.
          transaction(requires_new: true) do
            super.tap do |upgraded|
              # From the model's default scope rather than the lookup's, whose
              # conditions select this token and not the ones exchanged for it.
              if upgraded
                default_scoped.where(previous_refresh_token: matched).update_all(previous_refresh_token: instance.refresh_token)
              else
                adopt_concurrent_upgrade(instance, plain_secret)
              end
            end
          end
        end
      end

      # The upgrade was not written because the row no longer held the
      # matched value. When a concurrent upgrade of the same refresh token
      # wrote it, the instance takes the value now stored: a token issued
      # from it refers to it by that value, which the concurrent upgrade's
      # update of the successors could not reach. That write has committed by
      # now, since this one waited for its row lock before finding nothing to
      # write. The token's row is read with a lock, which sees that write
      # even where a plain read sees the surrounding transaction's earlier
      # snapshot (MySQL's REPEATABLE READ), and compared the way the
      # strategy compares secrets. After any other change, or once the row
      # is gone, the instance keeps the matched value, as it does on a model
      # without a primary key, which has no row of its own to read. Spelled
      # without `pick`, which the gemspec's Rails floor predates.
      def adopt_concurrent_upgrade(instance, plain_secret)
        return unless primary_key

        row = default_scoped.lock.where(primary_key => [instance.id])
        stored = row.pluck(:refresh_token).first # rubocop:disable Rails/Pick
        return unless stored && secret_strategy.secret_matches?(plain_secret, stored)

        restore_matched_secret(instance, :refresh_token, stored)
      end
      private :adopt_concurrent_upgrade

      # Revokes AccessToken records that have not been revoked and associated
      # with the specific Application and Resource Owner.
      #
      # @param application_id [Integer]
      #   ID of the Application
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   instance of the Resource Owner model or it's ID
      #
      def revoke_all_for(application_id, resource_owner, clock = Time)
        with_primary_role do
          by_resource_owner(resource_owner)
            .where(
              application_id: application_id,
              revoked_at: nil,
            )
            .update_all(revoked_at: clock.now.utc)
        end
      end

      # Looking for not revoked Access Token with a matching set of scopes
      # that belongs to specific Application and Resource Owner.
      #
      # @param application [Doorkeeper::Application]
      #   Application instance
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   Resource Owner model instance or it's ID
      # @param scopes [String, Doorkeeper::OAuth::Scopes]
      #   set of scopes
      # @param custom_attributes [Nilable Hash]
      #   A nil value, or hash with keys corresponding to the custom attributes
      #   configured with the `custom_access_token_attributes` config option.
      #   A nil value will ignore custom attributes, while an empty hash will
      #   only match tokens that have no custom attributes set.
      #
      # @yield [token] optional additional predicate a token must satisfy to
      #   count as a match (e.g. the refresh token requirement of the request).
      #
      # @return [Doorkeeper::AccessToken, nil] Access Token instance or
      #   nil if matching record was not found
      #
      def matching_token_for(application, resource_owner, scopes, custom_attributes: nil, include_expired: true, &filter)
        tokens = authorized_tokens_for(application&.id, resource_owner)
        tokens = tokens.not_expired unless include_expired
        find_matching_token(tokens, application, custom_attributes, scopes, &filter)
      end

      # Interface to enumerate access token records in batches in order not
      # to bloat the memory. Could be overloaded in any ORM extension.
      #
      def find_access_token_in_batches(relation, **args, &block)
        relation.find_in_batches(**args, &block)
      end

      # Enumerates AccessToken records in batches to find a matching token.
      # Batching is required in order not to pollute the memory if Application
      # has huge amount of associated records.
      #
      # ActiveRecord 5.x - 6.x ignores custom ordering so we can't perform a
      # database sort by created_at. Only the newest matching record seen so
      # far is kept while the batches are scanned, so memory stays bounded by
      # the batch size.
      #
      # @param relation [ActiveRecord::Relation]
      #   Access tokens relation
      # @param application [Doorkeeper::Application]
      #   Application instance
      # @param scopes [String, Doorkeeper::OAuth::Scopes]
      #   set of scopes
      # @param custom_attributes [Nilable Hash]
      #   A nil value, or hash with keys corresponding to the custom attributes
      #   configured with the `custom_access_token_attributes` config option.
      #   A nil value will ignore custom attributes, while an empty hash will
      #   only match tokens that have no custom attributes set.
      #
      # @yield [token] optional additional predicate a token must satisfy to
      #   count as a match. It is not called for tokens that are not newer
      #   than the current match.
      #
      # @return [Doorkeeper::AccessToken, nil] Access Token instance or
      #   nil if matching record was not found
      #
      def find_matching_token(relation, application, custom_attributes, scopes, &filter)
        return nil unless relation

        scopes_matcher = scopes_matcher_for(scopes, application&.scopes)
        return nil unless scopes_matcher

        matching_token = nil
        batch_size = Doorkeeper.configuration.token_lookup_batch_size

        find_access_token_in_batches(relation, batch_size: batch_size) do |batch|
          batch.each do |token|
            # Ties on created_at keep the token found first.
            next if matching_token && older_or_tied?(token, matching_token)
            next unless candidate_matches?(token, scopes_matcher, custom_attributes, &filter)

            matching_token = select_newer_match(matching_token, token)
          end
        end

        matching_token
      end

      def older_or_tied?(candidate, current)
        return true if candidate.created_at.nil? && current.created_at.nil?
        return false if candidate.created_at.nil? || current.created_at.nil?

        candidate.created_at <= current.created_at
      end
      private :older_or_tied?

      def select_newer_match(current, candidate)
        return candidate if current.nil?

        if candidate.created_at.nil? || current.created_at.nil?
          raise ArgumentError, "comparison of #{candidate.created_at.class} with #{current.created_at.class} failed"
        end

        candidate
      end
      private :select_newer_match

      def candidate_matches?(token, scopes_matcher, custom_attributes)
        scopes_matcher.call(token.scopes) &&
          custom_attributes_match?(token, custom_attributes) &&
          (!block_given? || yield(token))
      end
      private :candidate_matches?

      # Builds the predicate `find_matching_token` applies to the scopes of
      # each candidate token, or returns nil when no token can match.
      #
      # Whether the requested scopes are valid does not depend on the
      # candidate, so with the stock `scopes_match?` they are validated once
      # here. A model that overrides `scopes_match?` has it called for each
      # candidate that is not skipped by timestamp ordering.
      def scopes_matcher_for(scopes, app_scopes)
        normalized_scopes = scopes.is_a?(String) ? Doorkeeper::OAuth::Scopes.from_string(scopes) : scopes

        if normalized_scopes.nil? || method(:scopes_match?).owner != Doorkeeper::AccessTokenMixin::ClassMethods
          return ->(token_scopes) { scopes_match?(token_scopes, normalized_scopes, app_scopes) }
        end

        return nil unless valid_scope_input?(scopes, normalized_scopes, app_scopes)

        requested = normalized_scopes.sort
        ->(token_scopes) { token_scopes.sort == requested }
      end
      private :scopes_matcher_for

      def valid_scope_input?(raw_scopes, normalized_scopes, app_scopes)
        if normalized_scopes.empty?
          !(raw_scopes.is_a?(String) && raw_scopes.match?(/[\n\r\t]/))
        else
          requested_scopes_valid?(raw_scopes, app_scopes)
        end
      end
      private :valid_scope_input?

      # Checks whether a candidate token for reuse matches the refresh token
      # requirement of the current request.
      #
      # The candidate's refresh token presence must match what the request asks
      # for, in both directions. A request that expects a refresh token (e.g. an
      # authorization_code or password grant while `use_refresh_token` is
      # enabled) must not reuse a token issued without one, or the response would
      # silently omit the refresh token. Conversely, a request that does not ask
      # for a refresh token must not reuse a token that carries one, or the
      # response would return a refresh token the request never requested (this
      # is reachable when `refresh_token_enabled` is a per-request callable).
      # When no matching token satisfies the requirement a fresh token is
      # issued instead.
      #
      # @param access_token [Doorkeeper::AccessToken]
      #   the candidate token for reuse
      # @param token_attributes [Hash]
      #   attributes for the token being requested
      #
      # @return [Boolean] true if the candidate token's refresh token presence
      #   matches the request's refresh token requirement, false otherwise
      #
      def refresh_token_matches?(access_token, token_attributes)
        access_token.refresh_token.present? == !!token_attributes[:use_refresh_token]
      end

      # Checks whether a candidate token's refresh token carries the scope
      # the current request grants.
      #
      # A refresh token issued for a grant carries that grant's scope
      # (RFC 6749 §6). A candidate whose refresh token was granted a wider
      # scope than the access token it is paired with (a chain narrowed by an
      # earlier refresh) would hand the new grant a refresh token able to mint
      # more than the grant allows, so it is not reused. Rows without a stored
      # granted scope (no column, or created before its migration) report the
      # access token scope and match as before, and a candidate without a
      # refresh token has nothing to mint with, so its stored value is not
      # consulted.
      #
      # @param access_token [Doorkeeper::AccessToken]
      #   the candidate token for reuse
      # @param scopes [Doorkeeper::OAuth::Scopes]
      #   scopes the request grants
      #
      # @return [Boolean] true if the candidate's refresh token scope equals
      #   the requested scopes, false otherwise
      #
      def refresh_token_scopes_match?(access_token, scopes)
        return true unless refresh_token_scopes_supported?
        return true if access_token.refresh_token.blank?

        access_token.refresh_token_scopes == scopes
      end

      # Checks whether a candidate token's refresh token can still be used.
      #
      # A row whose refresh token was revoked on its own (see
      # +previous_access_token_kept_on_refresh?+) keeps a usable access token,
      # so it is still among the authorized tokens, but reusing it would hand
      # the client a refresh token the token endpoint refuses. A candidate
      # without a refresh token has nothing to refuse.
      #
      # @param access_token [Doorkeeper::AccessToken]
      #   the candidate token for reuse
      #
      # @return [Boolean] true if the candidate has no refresh token or one
      #   that is not revoked, false otherwise
      #
      def refresh_token_usable?(access_token)
        access_token.refresh_token.blank? || !access_token.refresh_token_revoked?
      end

      # Checks whether the token scopes match the scopes from the parameters
      #
      # @param token_scopes [#to_s]
      #   set of scopes (any object that responds to `#to_s`)
      # @param param_scopes [Doorkeeper::OAuth::Scopes]
      #   scopes from params
      # @param app_scopes [Doorkeeper::OAuth::Scopes]
      #   Application scopes
      #
      # @return [Boolean] true if the param scopes match the token scopes,
      #   and all the param scopes are defined in the application (or in the
      #   server configuration if the application doesn't define any scopes),
      #   and false in other cases
      #
      def scopes_match?(token_scopes, param_scopes, app_scopes)
        return true if token_scopes.empty? && param_scopes.empty?

        (token_scopes.sort == param_scopes.sort) && requested_scopes_valid?(param_scopes, app_scopes)
      end

      def requested_scopes_valid?(param_scopes, app_scopes)
        Doorkeeper::OAuth::Helpers::ScopeChecker.valid?(
          scope_str: param_scopes.to_s,
          server_scopes: Doorkeeper.config.scopes,
          app_scopes: app_scopes,
        )
      end
      private :requested_scopes_valid?

      # Checks whether the token custom attribute values match the custom
      # attributes from the parameters.
      #
      # @param token [Doorkeeper::AccessToken]
      #   The access token whose custom attributes are being compared
      #   to the custom_attributes.
      #
      # @param custom_attributes [Hash]
      #   A hash of the attributes for which we want to determine whether
      #   the token's custom attributes match.
      #
      # @return [Boolean] true if the token's custom attribute values
      #   match those in the custom_attributes, or if both are empty/blank.
      #   False otherwise.
      def custom_attributes_match?(token, custom_attributes)
        return true if custom_attributes.nil?

        token_attribs = token.custom_attributes
        return true if token_attribs.blank? && custom_attributes.blank?

        Doorkeeper.config.custom_access_token_attributes.all? do |attribute|
          token_attribs[attribute] == custom_attributes[attribute]
        end
      end

      # RFC 8707: checks whether an existing token's audience matches the
      # requested resource indicators. Used during token reuse to prevent
      # returning a token audience-restricted to one resource for a request
      # targeting a different resource.
      #
      # The comparison runs whenever either side carries a resource, even when
      # no validator is configured: a grant bound to resources still restricts
      # the token's audience (see AuthorizationCodeRequest), so reuse must not
      # silently widen it by matching an unrestricted or differently-scoped
      # token. When both sides are blank the tokens are unrestricted and match.
      #
      # @param token [Doorkeeper::AccessToken] existing token
      # @param requested_resource [String, nil] space-delimited resource URIs
      # @return [Boolean]
      def resource_indicators_match?(token, requested_resource)
        token_resource = token.try(:resource)

        # Both blank — neither is audience-restricted, match.
        return true if token_resource.blank? && requested_resource.blank?
        # One blank, the other not — mismatch.
        return false if token_resource.blank? || requested_resource.blank?

        # Both present — compare as sorted sets.
        token_resource.split.sort == requested_resource.split.sort
      end

      # RFC 8707: resource indicators are supported only when the
      # `resource` column exists (added by the
      # `doorkeeper:resource_indicators` generator).
      def resource_indicators_supported?
        column_names.include?("resource")
      end

      # RFC 6749 §6: a refresh token keeps the scope originally granted by the
      # resource owner even when the access tokens issued with it are
      # narrowed, so that a later refresh can restore the granted scope.
      # Doorkeeper tracks that scope in the `refresh_token_scopes` column
      # (added by the `doorkeeper:refresh_token_scopes` generator). Without
      # the column a refresh is validated against the presented access
      # token's scope, so a narrowed refresh permanently narrows the chain.
      #
      # @return [Boolean] true if the refresh_token_scopes column exists
      #
      def refresh_token_scopes_supported?
        column_names.include?("refresh_token_scopes")
      end

      # A refresh token shares its row with the access token it was issued
      # with, so revoking the row (+revoked_at+) revokes both. The
      # `refresh_token_revoked_at` column (added by the
      # `doorkeeper:refresh_token_revoked_at` generator) lets the refresh
      # token be revoked on its own.
      #
      # @return [Boolean] true if the refresh_token_revoked_at column exists
      #
      def refresh_token_revoked_at_supported?
        column_names.include?("refresh_token_revoked_at")
      end

      # Determines if the refresh grant leaves the previous access token
      # usable until it expires and revokes only the refresh token it was
      # issued with. Requires both the `refresh_token_revoked_at` column and
      # the +revoke_previous_access_token_on_refresh+ option set to false,
      # so that adding the column alone changes nothing.
      #
      # @return [Boolean] true if only the refresh token is revoked on refresh
      #
      def previous_access_token_kept_on_refresh?
        !Doorkeeper.config.revoke_previous_access_token_on_refresh &&
          refresh_token_revoked_at_supported?
      end

      # Every refresh creates a new record, and nothing else links the
      # records of one refresh chain together. The
      # `refresh_token_family_id` column (added by the
      # `doorkeeper:refresh_token_family_id` generator) carries one
      # identifier along the chain, so that revoking a refresh token can
      # reach the access tokens issued earlier from the same authorization
      # grant (RFC 7009 §2.1). Without the column only the record of the
      # presented token is revoked.
      #
      # @return [Boolean] true if the refresh_token_family_id column exists
      #
      def refresh_token_family_supported?
        column_names.include?("refresh_token_family_id")
      end

      # Revokes AccessToken records of a refresh token family that have not
      # been revoked yet. A revocation time in the future does not count as
      # revoked (see `#revoked?`), so such a record is revoked right away, as
      # `#revoke` does for a single record.
      #
      # The Application is part of the condition so that a family identifier
      # can never reach the tokens of another client, whatever a host app
      # stores in the column.
      #
      # The records are written with one `update_all`, as `.revoke_all_for`
      # writes its records: no model callbacks or validations run for them,
      # so an audit log or a cache kept up to date from callbacks of the
      # access token model does not see this revocation.
      #
      # @param family_id [String]
      #   refresh token family identifier
      # @param application_id [Integer, nil]
      #   ID of the Application the family belongs to
      #
      # @return [Time, nil] revocation time written, nil when there is no
      #   family to revoke
      #
      def revoke_refresh_token_family(family_id, application_id, clock = Time)
        return if family_id.blank? || !refresh_token_family_supported?

        now = clock.now.utc
        family = where(refresh_token_family_id: family_id, application_id: application_id)

        with_primary_role do
          family
            .where(revoked_at: nil)
            .or(family.where(arel_table[:revoked_at].gt(now)))
            .update_all(revoked_at: now)
        end

        now
      end

      # Looking for not expired AccessToken record with a matching set of
      # scopes that belongs to specific Application and Resource Owner.
      # If it doesn't exists - then creates it.
      #
      # @param application [Doorkeeper::Application]
      #   Application instance
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   Resource Owner model instance or it's ID
      # @param scopes [#to_s]
      #   set of scopes (any object that responds to `#to_s`)
      # @param token_attributes [Hash]
      #   Additional attributes to use when creating a token
      # @option token_attributes [Integer] :expires_in
      #   token lifetime in seconds. It is used as given for a new token: with
      #   +public_client_access_token_expires_in+ configured, pass a TTL
      #   already capped for the application (see
      #   +Doorkeeper::OAuth::Authorization::Token.access_token_expires_in+ or
      #   +.cap_for_public_client+), since an existing token that outlives the
      #   cap is not reused for a public client
      # @option token_attributes [Boolean] :use_refresh_token
      #   whether to use the refresh token
      #
      # @return [Doorkeeper::AccessToken] existing record or a new one
      #
      def find_or_create_for(application:, resource_owner:, scopes:, **token_attributes)
        scopes = Doorkeeper::OAuth::Scopes.from_string(scopes) if scopes.is_a?(String)

        if Doorkeeper.config.reuse_access_token
          # An empty hash must stay distinct from nil here: nil ignores custom
          # attributes when matching, while an empty hash only matches tokens
          # that have no custom attributes set.
          custom_attributes = extract_custom_attributes(token_attributes)
          # The refresh token requirement participates in the matching itself
          # rather than being checked on its single newest result: the newest
          # matching token may carry the wrong refresh token presence (e.g. it
          # was issued through a grant with a different `use_refresh_token`)
          # while an older token satisfies the request and can still be reused.
          #
          # RFC 8707: resource indicators must also match so that a token
          # audience-restricted to one resource is never reused for another.
          #
          # A token that would outlive +public_client_access_token_expires_in+
          # is not handed out again either, so the cap holds for a public
          # client whatever tokens it was issued before.
          requested_resource = token_attributes[:resource]

          access_token = matching_token_for(
            application, resource_owner, scopes, custom_attributes: custom_attributes, include_expired: false,
          ) do |token|
            refresh_token_matches?(token, token_attributes) &&
              refresh_token_usable?(token) &&
              refresh_token_scopes_match?(token, scopes) &&
              resource_indicators_match?(token, requested_resource) &&
              Doorkeeper::OAuth::Authorization::Token.within_public_client_expires_in?(
                Doorkeeper.config, application, token,
              )
          end

          # Nor is a token whose refresh token the refresh_token grant would
          # refuse once +refresh_token_transition_period+ is over. That takes
          # a query, so it is asked of the chosen token only, not of every
          # candidate: a token is issued instead when it fails.
          return access_token if access_token&.reusable? && !refresh_token_transition_over?(access_token)
        end

        create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          **token_attributes,
        )
      end

      # Creates a not expired AccessToken record with a matching set of
      # scopes that belongs to specific Application and Resource Owner.
      #
      # @param application [Doorkeeper::Application]
      #   Application instance
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   Resource Owner model instance or it's ID
      # @param scopes [#to_s]
      #   set of scopes (any object that responds to `#to_s`)
      # @param token_attributes [Hash]
      #   Additional attributes to use when creating a token
      # @option token_attributes [Integer] :expires_in
      #   token lifetime in seconds
      # @option token_attributes [Boolean] :use_refresh_token
      #   whether to use the refresh token
      #
      # @return [Doorkeeper::AccessToken] new access token
      #
      def create_for(application:, resource_owner:, scopes:, **token_attributes)
        token_attributes[:application] = application
        token_attributes[:scopes] = scopes.to_s

        if Doorkeeper.config.polymorphic_resource_owner?
          token_attributes[:resource_owner] = resource_owner
        else
          token_attributes[:resource_owner_id] = resource_owner_id_for(resource_owner)
        end

        with_primary_role do
          create!(token_attributes)
        end
      end

      # Looking for not revoked Access Token records that belongs to specific
      # Application and Resource Owner.
      #
      # @param application_id [Integer]
      #   ID of the Application model instance
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   Resource Owner model instance or it's ID
      #
      # @return [ActiveRecord::Relation]
      #   collection of matching AccessToken objects
      #
      def authorized_tokens_for(application_id, resource_owner)
        by_resource_owner(resource_owner).where(
          application_id: application_id,
          revoked_at: nil,
        )
      end

      # Convenience method for backwards-compatibility, return the last
      # matching token for the given Application and Resource Owner.
      #
      # @param application_id [Integer]
      #   ID of the Application model instance
      # @param resource_owner [ActiveRecord::Base, Integer]
      #   ID of the Resource Owner model instance
      #
      # @return [Doorkeeper::AccessToken, nil] matching AccessToken object or
      #   nil if nothing was found
      #
      def last_authorized_token_for(application_id, resource_owner)
        authorized_tokens_for(application_id, resource_owner)
          .ordered_by(:created_at, :desc)
          .first
      end

      ##
      # Determines the secret storing transformer
      # Unless configured otherwise, uses the plain secret strategy
      #
      # @return [Doorkeeper::SecretStoring::Base]
      #
      def secret_strategy
        ::Doorkeeper.config.token_secret_strategy
      end

      ##
      # Determine the fallback storing strategy
      # Unless configured, there will be no fallback
      def fallback_secret_strategy
        ::Doorkeeper.config.token_secret_fallback_strategy
      end

      # Extracts the token's custom attributes (defined by the
      # custom_access_token_attributes config option) from the token's attributes.
      #
      # @param attributes [Hash]
      #   A hash of the access token's attributes.
      # @return [Hash]
      #   A hash containing only the custom access token attributes.
      def extract_custom_attributes(attributes)
        attributes.with_indifferent_access.slice(
          *Doorkeeper.configuration.custom_access_token_attributes,
        )
      end
    end

    # Access Token type: Bearer.
    # @see https://datatracker.ietf.org/doc/html/rfc6750
    #   The OAuth 2.0 Authorization Framework: Bearer Token Usage
    #
    def token_type
      "Bearer"
    end

    def use_refresh_token?
      @use_refresh_token ||= false
      !!@use_refresh_token
    end

    # Scope the refresh token was issued with: the scope originally granted
    # by the resource owner (RFC 6749 §6), which the refresh grant validates
    # a requested scope against and issues the next refresh token with.
    #
    # Falls back to the access token scope when the `refresh_token_scopes`
    # column is absent or empty (rows that predate its migration), which is
    # the behavior Doorkeeper had before the column existed.
    #
    # @return [Doorkeeper::OAuth::Scopes] refresh token scope
    #
    def refresh_token_scopes
      stored = refresh_token_scopes_string
      return scopes if stored.blank?

      OAuth::Scopes.from_string(stored)
    end

    # @param value [String, Array, Doorkeeper::OAuth::Scopes, nil]
    #   scope to store; normalized the same way `scopes=` is. A blank value
    #   means "no explicit granted scope", so `generate_refresh_token` derives
    #   it from the access token scope as if nothing had been assigned.
    #   Ignored when the `refresh_token_scopes` column is absent, so a host
    #   app that assigns it ahead of the migration keeps the fallback above
    #   instead of failing on the missing attribute.
    def refresh_token_scopes=(value)
      return unless self.class.refresh_token_scopes_supported?

      normalized =
        if value.is_a?(Array)
          OAuth::Scopes.from_array(value).to_s
        else
          OAuth::Scopes.from_string(value.to_s).to_s
        end

      @refresh_token_scopes_assigned = normalized.present?
      super(normalized)
    end

    # Raw `refresh_token_scopes` column value, nil when the column is
    # absent.
    #
    # @return [String, nil]
    #
    def refresh_token_scopes_string
      return unless self.class.refresh_token_scopes_supported?

      self[:refresh_token_scopes]
    end

    # Indicates whether the refresh token of this record has been revoked:
    # either together with the access token (+revoked_at+) or on its own
    # (+refresh_token_revoked_at+). A row revoked before the
    # `refresh_token_revoked_at` column existed therefore needs no backfill.
    #
    # The column is consulted whenever it exists, whatever
    # +revoke_previous_access_token_on_refresh+ says at the moment: turning
    # the option back on must not bring refresh tokens revoked under it back
    # to life.
    #
    # @return [Boolean] true if the refresh token is revoked
    #
    def refresh_token_revoked?
      return true if revoked?
      return false unless self.class.refresh_token_revoked_at_supported?

      refresh_revoked_at = self[:refresh_token_revoked_at]
      !!(refresh_revoked_at && refresh_revoked_at <= Time.now.utc)
    end

    # Revokes the refresh token after it was exchanged for a new one. The
    # access token issued with it is revoked as well unless
    # +previous_access_token_kept_on_refresh?+, in which case it stays usable
    # until it expires.
    #
    # Revoking a token through the revocation endpoint or +#revoke+ still
    # revokes the whole record (RFC 7009 §2.1).
    #
    # @param clock [Time] time object
    #
    def revoke_refresh_token(clock = Time)
      return revoke(clock) unless self.class.previous_access_token_kept_on_refresh?
      return if refresh_token_revoked?

      self.class.with_primary_role do
        update_attribute(:refresh_token_revoked_at, clock.now.utc)
      end
    end

    # Identifier shared by the records of one refresh chain, nil when the
    # `refresh_token_family_id` column is absent or the record has no family
    # (no refresh token, or created before the column's migration).
    #
    # @return [String, nil]
    #
    def refresh_token_family_id
      return unless self.class.refresh_token_family_supported?

      self[:refresh_token_family_id]
    end

    # Ignored when the `refresh_token_family_id` column is absent, so a host
    # app that assigns it ahead of the migration does not fail on the
    # missing attribute.
    def refresh_token_family_id=(value)
      return unless self.class.refresh_token_family_supported?

      super
    end

    # Returns the family identifier of the record, giving it one first when
    # it has a refresh token but no family yet (a record created before the
    # column's migration). The refresh grant calls this on the presented
    # refresh token so that such a chain is tracked from its next refresh on.
    #
    # The identifier is written only while the column is still empty, and
    # read back afterwards, so concurrent refreshes of the same token all
    # continue the same family.
    #
    # @return [String, nil] family identifier, nil when the column is absent
    #   or the record has no refresh token
    #
    def ensure_refresh_token_family_id!
      return unless self.class.refresh_token_family_supported?
      return refresh_token_family_id if refresh_token_family_id.present? || refresh_token.blank?

      row = row_before_write
      self.class.with_primary_role do
        persisted_row.where(refresh_token_family_id: nil).update_all(refresh_token_family_id: SecureRandom.uuid)
      end
      read_back_written_attribute(:refresh_token_family_id, row)

      refresh_token_family_id
    end

    # Revokes the record together with every record of its refresh token
    # family: the access tokens (and refresh tokens) issued from the same
    # authorization grant, as RFC 7009 §2.1 asks of the revocation of a
    # refresh token. Revokes the record alone when it has no family.
    #
    # The family is revoked by the single write of
    # `.revoke_refresh_token_family`, this record included, so that a failure
    # can never leave a family with some of its records revoked and others
    # not. That write runs no model callbacks or validations, for this record
    # either (`#revoke` does run callbacks): override this method in your
    # access token model, calling `super`, if an audit log or a cache has to
    # follow the revocation of a family.
    #
    # The record is left carrying the revocation time its row holds: the one
    # written here, or an earlier one when another request had already
    # revoked the family.
    #
    # @param clock [Time] time object
    #
    def revoke_refresh_token_family(clock = Time)
      family_id = refresh_token_family_id
      return revoke(clock) if family_id.blank?

      row = row_before_write
      now = self.class.revoke_refresh_token_family(family_id, application_id, clock)

      # A record that was already revoked was not written to.
      return if revoked_at && revoked_at <= now

      read_back_written_attribute(:revoked_at, row)
    end

    # JSON representation of the Access Token instance.
    #
    # @return [Hash] hash with token data
    def as_json(_options = {})
      {
        resource_owner_id: resource_owner_id,
        scope: scopes,
        expires_in: expires_in_seconds,
        application: { uid: application.try(:uid) },
        created_at: created_at.to_i,
      }.tap do |json|
        if Doorkeeper.configuration.polymorphic_resource_owner?
          json[:resource_owner_type] = resource_owner_type
        end
      end
    end

    # The token's custom attributes, as defined by
    # the custom_access_token_attributes config option.
    #
    # @return [Hash] hash of custom access token attributes.
    def custom_attributes
      self.class.extract_custom_attributes(attributes)
    end

    # Indicates whether the token instance have the same credential
    # as the other Access Token.
    #
    # @param access_token [Doorkeeper::AccessToken] other token
    #
    # @return [Boolean] true if credentials are same of false in other cases
    #
    def same_credential?(access_token)
      application_id == access_token.application_id &&
        same_resource_owner?(access_token)
    end

    # Indicates whether the token instance have the same credential
    # as the other Access Token.
    #
    # @param access_token [Doorkeeper::AccessToken] other token
    #
    # @return [Boolean] true if credentials are same of false in other cases
    #
    def same_resource_owner?(access_token)
      if Doorkeeper.configuration.polymorphic_resource_owner?
        resource_owner == access_token.resource_owner
      else
        resource_owner_id == access_token.resource_owner_id
      end
    end

    # Indicates if token is acceptable for specific scopes.
    #
    # @param scopes [Array<String>] scopes
    #
    # @return [Boolean] true if record is accessible and includes scopes or
    #   false in other cases
    #
    def acceptable?(scopes)
      accessible? && includes_scope?(*scopes)
    end

    # We keep a volatile copy of the raw refresh token for initial communication
    # The stored refresh_token may be mapped and not available in cleartext.
    def plaintext_refresh_token
      if secret_strategy.allows_restoring_secrets?
        secret_strategy.restore_secret(self, :refresh_token)
      else
        @raw_refresh_token
      end
    end

    # We keep a volatile copy of the raw token for initial communication
    # The stored refresh_token may be mapped and not available in cleartext.
    #
    # Some strategies allow restoring stored secrets (e.g. symmetric encryption)
    # while hashing strategies do not, so you cannot rely on this value
    # returning a present value for persisted tokens.
    def plaintext_token
      if secret_strategy.allows_restoring_secrets?
        secret_strategy.restore_secret(self, :token)
      else
        @raw_token
      end
    end

    # Revokes the token (see `Models::Revocable#revoke`) and, while it has
    # not been used, the refresh token it was exchanged for, as its first use
    # would have: that refresh token stays usable until then, so revoking
    # only this token would leave it exchangeable.
    #
    # The refresh token is revoked at once, also when the clock gives a later
    # time for this token: the reference to it is cleared now, so a first use
    # of this token before then would no longer revoke it.
    #
    # @param clock [Time] time object
    #
    def revoke(clock = Time)
      super.tap { revoke_previous_refresh_token! }
    end

    # Revokes token with `:refresh_token` equal to `:previous_refresh_token`
    # and clears `:previous_refresh_token` attribute. Only the refresh token
    # of that record is revoked when
    # `previous_access_token_kept_on_refresh?` (see `#revoke_refresh_token`).
    #
    def revoke_previous_refresh_token!
      return if !self.class.refresh_token_revoked_on_use? || previous_refresh_token.blank?

      # The lookups read the primary too: the reference is cleared whatever
      # they find, so a read replica that has not caught up would leave the
      # previous refresh token unrevoked for good.
      on_primary_role do
        (old_refresh_token || old_refresh_token_upgraded)&.revoke_refresh_token
        update_attribute(:previous_refresh_token, "")
      end
    end

    private

    # Searches for Access Token record with `:refresh_token` equal to
    # `:previous_refresh_token` value.
    #
    # @return [Doorkeeper::AccessToken, nil]
    #   Access Token record or nil if nothing found
    #
    def old_refresh_token
      @old_refresh_token ||= self.class.by_previous_refresh_token(previous_refresh_token)
    end

    # A previous refresh token found through the fallback strategy is
    # upgraded together with the +previous_refresh_token+ of the records it
    # was exchanged for (see `.upgrade_fallback_value`). This record may have
    # been read before that, still holding the old value: read the reference
    # again and, when it changed, look the previous refresh token up by it,
    # through the same lookup a model can override. Also without a fallback
    # strategy here: while a deploy turns one on, a process that already has
    # it can upgrade the reference this one read.
    def old_refresh_token_upgraded
      stored = stored_previous_refresh_token
      self.class.by_previous_refresh_token(stored) if stored.present? && stored != previous_refresh_token
    end

    # The reference as the row holds it now, or nil once the row is gone.
    # Only that column is read, so the rest of the record stays as the
    # caller has it. A list of one key value matches a composite primary
    # key's tuple as well as a single key's value. Spelled without `pick`,
    # which the gemspec's Rails floor predates.
    def stored_previous_refresh_token
      row = self.class.unscoped.where(self.class.primary_key => [id])
      row.pluck(:previous_refresh_token).first # rubocop:disable Rails/Pick
    end

    # Runs the block on the primary database when the model supports
    # multiple database roles. ORM extensions reimplement the model mixins
    # without that support.
    def on_primary_role(&block)
      return yield unless self.class.respond_to?(:with_primary_role)

      self.class.with_primary_role(&block)
    end

    # The row of the record, found by the configured primary key: it may be
    # named something other than `id`. The key value is wrapped in a list so
    # that a composite key matches too, which Active Record takes as a list
    # of key tuples.
    def persisted_row
      self.class.where(self.class.primary_key => [id])
    end

    # What the row of the record holds in the given columns, by column name,
    # read from the primary. Every column is nil when the row is gone.
    def persisted_values(columns)
      values = self.class.with_primary_role do
        # `pick` needs Rails 6, the gemspec still allows railties 5.
        persisted_row.limit(1).pluck(*columns).first # rubocop:disable Rails/Pick
      end

      # `pluck` answers the bare value for one column and a list for several.
      columns.zip(columns.one? ? [values] : values.to_a).to_h
    end

    # The row of the record as it is before an `update_all` goes past the
    # record, for `read_back_written_attribute` to compare with the row
    # afterwards. The row is compared with itself rather than with the
    # attributes of the record, so that the comparison does not depend on
    # how a value survives the round trip to the database. Only read under
    # optimistic locking, which is all it is needed for.
    def row_before_write
      persisted_values(self.class.column_names) if self.class.locking_enabled?
    end

    # Brings the record in step with a column that an `update_all` has just
    # written past it. The value is read back from the primary rather than
    # assumed: a concurrent request may have written the column first (a
    # refresh that gave the record its family, a revocation of the same
    # family), in which case the write left the row alone.
    #
    # Under optimistic locking `update_all` also bumps the lock column, which
    # would leave the record stale and have its next save refused. The lock
    # version of the row is taken over when the written column is all the
    # record misses of its row (see `only_column_written_since?`); otherwise
    # the record stays stale and its next save is still refused.
    #
    # Only what was read back is marked clean, so unrelated unsaved changes
    # of the record are kept (a `reload` would discard them).
    def read_back_written_attribute(column, before)
      column = column.to_s
      after = persisted_values(before ? self.class.column_names : [column])

      self[column] = after[column]
      synced = [column]

      if before && only_column_written_since?(column, before, after)
        lock = self.class.locking_column
        self[lock] = after[lock]
        synced << lock
      end

      clear_attribute_changes(synced)
    end

    # True when the record was up to date with its row before the write, the
    # row has a newer lock version now, and no column other than the written
    # one has changed since: the record then misses nothing but what was
    # just read back.
    #
    # The lock version alone does not say that. A write that finds the
    # column already set leaves the row alone, and a row one version ahead
    # may then be the work of a concurrent save that set the column together
    # with other attributes: taking its version over would let the record
    # save over attributes it never read.
    def only_column_written_since?(column, before, after)
      lock = self.class.locking_column

      before[lock].to_i == self[lock].to_i &&
        after[lock] != before[lock] &&
        before.except(column, lock) == after.except(column, lock)
    end

    # Generates the refresh token with the configured generator class
    # (see Doorkeeper.config), given the same attributes as the access
    # token's.
    #
    # @return [String] refresh token value
    #
    # @raise [Doorkeeper::Errors::UnableToGenerateToken]
    #   custom class doesn't implement .generate method
    # @raise [Doorkeeper::Errors::TokenGeneratorNotFound]
    #   custom class doesn't exist
    #
    def generate_refresh_token
      # A refresh token issued outside the refresh grant (authorization code,
      # password, or a host app creating the record itself) starts its chain
      # with the granted scope: the access token's own scope. The refresh
      # grant assigns the attribute explicitly to carry the presented refresh
      # token's scope forward instead.
      #
      # This callback runs on every validation of a new record, so the
      # derived value is written each time rather than only when blank:
      # a scope narrowed between `valid?` and `save` must not leave the
      # refresh token with the wider scope of the earlier validation. The
      # column is written directly so the derivation does not count as an
      # explicit assignment.
      self[:refresh_token_scopes] = scopes.to_s if self.class.refresh_token_scopes_supported? && !@refresh_token_scopes_assigned

      # A refresh token issued outside the refresh grant starts a new family;
      # the refresh grant assigns the family of the presented refresh token
      # instead. Kept across validations of the same new record.
      if self.class.refresh_token_family_supported? && self[:refresh_token_family_id].blank?
        self[:refresh_token_family_id] = SecureRandom.uuid
      end

      @raw_refresh_token = token_generator(Doorkeeper.config.refresh_token_generator)
        .generate(attributes_for_token_generator)
      secret_strategy.store_secret(self, :refresh_token, @raw_refresh_token)
    end

    # Generates and sets the token value with the
    # configured Generator class (see Doorkeeper.config).
    #
    # @return [String] generated token value
    #
    # @raise [Doorkeeper::Errors::UnableToGenerateToken]
    #   custom class doesn't implement .generate method
    # @raise [Doorkeeper::Errors::TokenGeneratorNotFound]
    #   custom class doesn't exist
    #
    def generate_token
      self.created_at ||= Time.now.utc

      @raw_token = token_generator.generate(attributes_for_token_generator)
      secret_strategy.store_secret(self, :token, @raw_token)
      @raw_token
    end

    # Set of attributes that would be passed to token generator to
    # generate unique token based on them.
    #
    #  @return [Hash] set of attributes
    #
    def attributes_for_token_generator
      {
        resource_owner_id: resource_owner_id,
        scopes: scopes,
        application: application,
        expires_in: expires_in,
        created_at: created_at,
      }.tap do |attributes|
        if Doorkeeper.config.polymorphic_resource_owner?
          attributes[:resource_owner] = resource_owner
        end

        attributes[:resource] = resource if self.class.resource_indicators_supported?

        Doorkeeper.config.custom_access_token_attributes.each do |attribute_name|
          attributes[attribute_name] = public_send(attribute_name)
        end
      end
    end

    def token_generator(generator_name = Doorkeeper.config.access_token_generator)
      generator = generator_name.constantize

      return generator if generator.respond_to?(:generate)

      raise Errors::UnableToGenerateToken, "#{generator} does not respond to `.generate`."
    rescue NameError
      raise Errors::TokenGeneratorNotFound, "#{generator_name} not found"
    end
  end
end
