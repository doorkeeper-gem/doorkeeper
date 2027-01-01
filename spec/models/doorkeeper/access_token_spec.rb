# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::AccessToken do
  subject(:access_token) { FactoryBot.build(:access_token) }

  it { expect(access_token).to be_valid }

  it_behaves_like "an accessible token"
  it_behaves_like "a revocable token"
  it_behaves_like "a unique token" do
    let(:factory_name) { :access_token }
  end

  module CustomGeneratorArgs
    def self.generate; end
  end

  describe "#generate_token" do
    it "generates a token using the default method" do
      FactoryBot.create :access_token

      token = FactoryBot.create :access_token
      expect(token.token).to be_a(String)
    end

    context "with hashing enabled" do
      let(:token) { FactoryBot.create :access_token }

      include_context "with token hashing enabled"

      it "holds a volatile plaintext token when created" do
        expect(token.plaintext_token).to be_a(String)
        expect(token.token)
          .to eq(hashed_or_plain_token_func.call(token.plaintext_token))

        # Finder method only finds the hashed token
        loaded = described_class.find_by(token: token.token)
        expect(loaded).to eq(token)
        expect(loaded.plaintext_token).to be_nil
        expect(loaded.token).to eq(token.token)
      end

      it "does not find_by plain text tokens" do
        expect(described_class.find_by(token: token.plaintext_token)).to be_nil
      end

      describe "with having a plain text token" do
        let(:plain_text_token) { "plain text token" }
        let(:access_token) { FactoryBot.create :access_token }

        before do
          # Assume we have a plain text token from before activating the option
          access_token.update_column(:token, plain_text_token)
        end

        context "without fallback lookup" do
          it "does not provide lookups with either through by_token" do
            expect(described_class.by_token(plain_text_token)).to be_nil
            expect(described_class.by_token(access_token.token)).to be_nil

            # And it does not touch the token
            access_token.reload
            expect(access_token.token).to eq(plain_text_token)
          end
        end

        context "with fallback lookup" do
          include_context "with token hashing and fallback lookup enabled"

          it "performs the fallback upgrade through the primary database role" do
            # The upgrade writes during a lookup, which automatic role
            # switching may route to a read replica (e.g. a GET request
            # authenticated with a plain token from before hashing was enabled).
            config_is_set(:enable_multiple_database_roles, true)
            expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_yield

            expect(described_class.by_token(plain_text_token)).to be_present
            expect(access_token.reload.token).not_to eq(plain_text_token)
          end

          it "upgrades it through a query that does not select the refresh token" do
            scope = described_class.select(described_class.column_names - ["refresh_token"])

            expect(scope.by_token(plain_text_token)).to be_present
            expect(access_token.reload.token).not_to eq(plain_text_token)
          end

          it "upgrades a plain token when falling back to it" do
            # Side-effect: This will automatically upgrade the token
            expect(described_class).to receive(:upgrade_fallback_value).and_call_original
            expect(described_class.by_token(plain_text_token))
              .to have_attributes(
                resource_owner_id: access_token.resource_owner_id,
                application_id: access_token.application_id,
                scopes: access_token.scopes,
              )

            # Will find subsequently by hashing the token
            expect(described_class.by_token(plain_text_token))
              .to have_attributes(
                resource_owner_id: access_token.resource_owner_id,
                application_id: access_token.application_id,
                scopes: access_token.scopes,
              )

            # Not all the ORM support :id PK
            if access_token.respond_to?(:id)
              expect(described_class.by_token(plain_text_token).id).to eq(access_token.id)
            end

            # And it modifies the token value
            access_token.reload
            expect(access_token.token).not_to eq(plain_text_token)
            expect(described_class.find_by(token: plain_text_token)).to be_nil
            expect(described_class.find_by(token: access_token.token)).not_to be_nil
          end
        end
      end
    end

    it "generates a token using a custom object" do
      eigenclass = class << CustomGeneratorArgs; self; end
      eigenclass.class_eval do
        remove_method :generate
      end
      module CustomGeneratorArgs
        def self.generate(opts = {})
          id = opts[:resource_owner_id] || opts[:resource_owner]&.id
          "custom_generator_token_#{id}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      owner = FactoryBot.create :resource_owner
      token = FactoryBot.create :access_token,
                                resource_owner_id: owner.id,
                                resource_owner_type: owner.class.name

      expect(token.token).to match(/custom_generator_token_\d+/)
    end

    it "allows the custom generator to access the application details" do
      eigenclass = class << CustomGeneratorArgs; self; end
      eigenclass.class_eval do
        remove_method :generate
      end

      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:application].name}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      token = FactoryBot.create :access_token
      expect(token.token).to match(/custom_generator_token_Application \d+/)
    end

    it "allows the custom generator to access the scopes" do
      eigenclass = class << CustomGeneratorArgs; self; end
      eigenclass.class_eval do
        remove_method :generate
      end
      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:scopes].count}_#{opts[:scopes]}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      token = FactoryBot.create :access_token, scopes: "public write"

      expect(token.token).to eq "custom_generator_token_2_public write"
    end

    it "allows the custom generator to access the expiry length" do
      eigenclass = class << CustomGeneratorArgs; self; end
      eigenclass.class_eval do
        remove_method :generate
      end
      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:expires_in]}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      token = FactoryBot.create :access_token
      expect(token.token).to eq "custom_generator_token_7200"
    end

    it "allows the custom generator to access the created time" do
      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:created_at].to_i}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      token = FactoryBot.create :access_token
      created_at = token.created_at
      expect(token.token).to eq "custom_generator_token_#{created_at.to_i}"
    end

    it "allows the custom generator to access the custom attributes" do
      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:tenant_name]}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
        custom_access_token_attributes [:tenant_name]
      end

      token = FactoryBot.create :access_token, tenant_name: "Tenant 1"
      expect(token.token).to eq "custom_generator_token_Tenant 1"
    end

    it "allows the custom generator to access the resource indicators" do
      module CustomGeneratorArgs
        def self.generate(opts = {})
          "custom_generator_token_#{opts[:resource]}"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      token = FactoryBot.create :access_token, resource: "https://api.example.com"
      expect(token.token).to eq "custom_generator_token_https://api.example.com"
    end

    it "raises an error if the custom object does not support generate" do
      module NoGenerate
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "NoGenerate"
      end

      expect { FactoryBot.create :access_token }.to(
        raise_error(Doorkeeper::Errors::UnableToGenerateToken),
      )
    end

    it "raises original error if something went wrong in custom generator" do
      eigenclass = class << CustomGeneratorArgs; self; end
      eigenclass.class_eval do
        remove_method :generate
      end

      module CustomGeneratorArgs
        def self.generate(_opts = {})
          raise LoadError, "custom behaviour"
        end
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "CustomGeneratorArgs"
      end

      expect { FactoryBot.create :access_token }.to(
        raise_error(LoadError),
      )
    end

    it "raises an error if the custom object does not exist" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        access_token_generator "Doorkeeper::NotReal"
      end

      expect { FactoryBot.create :access_token }.to(
        raise_error(Doorkeeper::Errors::TokenGeneratorNotFound, /NotReal/),
      )
    end
  end

  describe "refresh_token" do
    it "has empty refresh token if it was not required" do
      token = FactoryBot.create :access_token
      expect(token.refresh_token).to be_nil
    end

    it "generates a refresh token if it was requested" do
      token = FactoryBot.create :access_token, use_refresh_token: true
      expect(token.refresh_token).not_to be_nil
    end

    context "with a custom refresh_token_generator" do
      module CustomRefreshTokenGenerator
        def self.generate(opts = {})
          "custom_refresh_token_#{opts[:application].name}_#{opts[:scopes]}"
        end
      end

      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          refresh_token_generator "CustomRefreshTokenGenerator"
        end
      end

      it "generates the refresh token with it, given the token's attributes" do
        token = FactoryBot.create :access_token, use_refresh_token: true, scopes: "public"
        expect(token.refresh_token).to eq "custom_refresh_token_#{token.application.name}_public"
      end

      it "leaves the access token to access_token_generator" do
        token = FactoryBot.create :access_token, use_refresh_token: true
        expect(token.token).not_to start_with("custom_refresh_token_")
      end
    end

    it "raises an error if the refresh token generator does not support generate" do
      module NoRefreshTokenGenerate
      end

      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        refresh_token_generator "NoRefreshTokenGenerate"
      end

      expect { FactoryBot.create :access_token, use_refresh_token: true }.to(
        raise_error(Doorkeeper::Errors::UnableToGenerateToken, /NoRefreshTokenGenerate/),
      )
    end

    it "raises an error if the refresh token generator does not exist" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        refresh_token_generator "Doorkeeper::NotRealRefresh"
      end

      expect { FactoryBot.create :access_token, use_refresh_token: true }.to(
        raise_error(Doorkeeper::Errors::TokenGeneratorNotFound, /NotRealRefresh/),
      )
    end

    it "is not valid if token exists" do
      token1 = FactoryBot.create :access_token, use_refresh_token: true
      token2 = FactoryBot.create :access_token, use_refresh_token: true
      token2.refresh_token = token1.refresh_token
      expect(token2).not_to be_valid
    end

    it "expects database to raise an error if refresh tokens are the same" do
      token1 = FactoryBot.create :access_token, use_refresh_token: true
      token2 = FactoryBot.create :access_token, use_refresh_token: true
      expect do
        token2.refresh_token = token1.refresh_token
        token2.save(validate: false)
      end.to raise_error(uniqueness_error)
    end

    context "with hashing enabled" do
      include_context "with token hashing enabled"
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      it "holds a volatile refresh token when created" do
        expect(token.plaintext_refresh_token).to be_a(String)
        expect(token.refresh_token)
          .to eq(hashed_or_plain_token_func.call(token.plaintext_refresh_token))

        # Finder method only finds the hashed token
        loaded = described_class.find_by(refresh_token: token.refresh_token)
        expect(loaded).to eq(token)
        expect(loaded.plaintext_refresh_token).to be_nil
        expect(loaded.refresh_token).to eq(token.refresh_token)
      end

      it "does not find_by plain text refresh tokens" do
        expect(described_class.find_by(refresh_token: token.plaintext_refresh_token)).to be_nil
      end

      describe "with having a plain text token" do
        let(:plain_refresh_token) { "plain refresh token" }
        let(:access_token) { FactoryBot.create :access_token }

        # The successor refers to the token by the value stored before the
        # upgrade (`stored_before`), whatever the fallback strategy.
        shared_examples "a link to the token kept across its upgrade" do
          it "is revoked on first use of a successor read before the upgrade" do
            read_before = described_class.find(successor.id)

            described_class.by_refresh_token(plain_refresh_token)
            # Through the lookup a model can override, like the first one.
            allow(described_class).to receive(:by_previous_refresh_token).and_call_original
            expect(described_class).to receive(:by_previous_refresh_token)
              .with(access_token.reload.refresh_token).and_call_original
            read_before.revoke_previous_refresh_token!

            expect(access_token.reload).to be_revoked
            expect(successor.reload.previous_refresh_token).to eq("")
          end

          # A request whose own upgrade loses to a concurrent one issues its
          # token after that one updated the successors.
          it "takes the value stored by a concurrent upgrade it lost to" do
            allow(described_class).to receive(:write_upgraded_secret) do |instance, attr|
              # The concurrent upgrade writes the same value first.
              described_class.where(id: instance.id).update_all(attr => instance.read_attribute(attr))
              false
            end

            found = described_class.by_refresh_token(plain_refresh_token)

            expect(found.refresh_token).not_to eq(stored_before)
            expect(found.refresh_token).to eq(access_token.reload.refresh_token)
            expect(found).not_to be_changed
          end

          it "keeps the matched value when its row is gone" do
            allow(described_class).to receive(:write_upgraded_secret) do |instance|
              described_class.where(id: instance.id).delete_all
              false
            end

            found = described_class.by_refresh_token(plain_refresh_token)

            expect(found.refresh_token).to eq(stored_before)
          end

          it "keeps the matched value after losing to another change" do
            allow(described_class).to receive(:write_upgraded_secret) do |instance|
              described_class.where(id: instance.id).update_all(refresh_token: "replaced")
              false
            end

            found = described_class.by_refresh_token(plain_refresh_token)

            expect(found.refresh_token).to eq(stored_before)
          end

          # Without a primary key there is no row of its own to read again.
          it "keeps the matched value on a model without a primary key" do
            allow(described_class).to receive(:primary_key).and_return(nil)
            allow(described_class).to receive(:write_upgraded_secret) do |instance, attr|
              described_class.where(id: instance.id).update_all(attr => instance.read_attribute(attr))
              false
            end

            found = described_class.by_refresh_token(plain_refresh_token)

            expect(found.refresh_token).to eq(stored_before)
            expect(found).not_to be_changed
          end
        end

        before do
          # Assume we have a plain text token from before activating the option
          access_token.update_column(:refresh_token, plain_refresh_token)
        end

        context "without fallback lookup" do
          it "does not provide lookups with either through by_token" do
            expect(described_class.by_refresh_token(plain_refresh_token)).to be_nil
            expect(described_class.by_refresh_token(access_token.refresh_token)).to be_nil

            # And it does not touch the token
            access_token.reload
            expect(access_token.refresh_token).to eq(plain_refresh_token)
          end
        end

        context "with fallback lookup" do
          include_context "with token hashing and fallback lookup enabled"

          it "upgrades a plain token when falling back to it" do
            # Side-effect: This will automatically upgrade the token
            expect(described_class).to receive(:upgrade_fallback_value).and_call_original
            expect(described_class.by_refresh_token(plain_refresh_token))
              .to have_attributes(
                token: access_token.token,
                resource_owner_id: access_token.resource_owner_id,
                application_id: access_token.application_id,
              )

            # Will find subsequently by hashing the token
            expect(described_class.by_refresh_token(plain_refresh_token))
              .to have_attributes(
                token: access_token.token,
                resource_owner_id: access_token.resource_owner_id,
                application_id: access_token.application_id,
              )

            # Not all the ORM support :id PK
            if access_token.respond_to?(:id)
              expect(described_class.by_refresh_token(plain_refresh_token).id).to eq(access_token.id)
            end

            # And it modifies the token value
            access_token.reload
            expect(access_token.refresh_token).not_to eq(plain_refresh_token)
            expect(described_class.find_by(refresh_token: plain_refresh_token)).to be_nil
            expect(described_class.find_by(refresh_token: access_token.refresh_token)).not_to be_nil
          end

          # Tokens without a predecessor hold a blank previous_refresh_token,
          # which a blank stored refresh token must not be taken to be.
          it "leaves blank successor references alone when a blank refresh token is upgraded" do
            allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(true)
            access_token.update_column(:refresh_token, "")
            unrelated = FactoryBot.create :access_token

            described_class.by_refresh_token("")

            expect(unrelated.reload.previous_refresh_token).to eq("")
          end

          # The token it was exchanged for refers to it by its stored value,
          # and finds it by that value to revoke it on first use.
          context "when it was exchanged for another token" do
            let(:stored_before) { plain_refresh_token }
            let!(:successor) do
              FactoryBot.create :access_token, previous_refresh_token: plain_refresh_token
            end

            before do
              allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(true)
            end

            it_behaves_like "a link to the token kept across its upgrade"

            # A plain read can see an earlier snapshot of the surrounding
            # transaction, from before the concurrent upgrade (MySQL's
            # REPEATABLE READ). SQLite has no locking reads to show it.
            it "checks for a concurrent upgrade with a locking read" do
              allow(described_class).to receive(:write_upgraded_secret) do |instance, attr|
                described_class.where(id: instance.id).update_all(attr => instance.read_attribute(attr))
                false
              end
              checks = []
              allow(described_class).to receive(:default_scoped).and_wrap_original do |original, *args, **options|
                original.call(*args, **options).extending do
                  define_method(:pluck) do |*columns|
                    checks << lock_value
                    super(*columns)
                  end
                end
              end

              described_class.by_refresh_token(plain_refresh_token)

              expect(checks).to eq([true])
            end

            # Exchanged more than once in the transition period, it has several.
            it "upgrades every successor's reference with it" do
              other_successor = FactoryBot.create :access_token, previous_refresh_token: plain_refresh_token

              described_class.by_refresh_token(plain_refresh_token)

              expect(access_token.reload.refresh_token).not_to eq(plain_refresh_token)
              expect(successor.reload.previous_refresh_token).to eq(access_token.refresh_token)
              expect(other_successor.reload.previous_refresh_token).to eq(access_token.refresh_token)
              expect(described_class.by_previous_refresh_token(successor.previous_refresh_token)).to eq(access_token)
            end

            # The lookup's own conditions select the token, not its successors.
            it "upgrades the successor's reference when the token is looked up within a scope" do
              described_class.where(id: access_token.id).by_refresh_token(plain_refresh_token)

              expect(access_token.reload.refresh_token).not_to eq(plain_refresh_token)
              expect(successor.reload.previous_refresh_token).to eq(access_token.refresh_token)
            end

            it "leaves the successor's reference alone when the upgrade was not written" do
              allow(described_class).to receive(:write_upgraded_secret).and_return(false)

              described_class.by_refresh_token(plain_refresh_token)

              expect(access_token.reload.refresh_token).to eq(plain_refresh_token)
              expect(successor.reload.previous_refresh_token).to eq(plain_refresh_token)
            end

            # Answers whether the code runs inside `with_primary_role`.
            def track_primary_role
              role = { primary: false }
              allow(described_class).to receive(:with_primary_role).and_wrap_original do |original, &block|
                original.call do
                  was = role[:primary]
                  role[:primary] = true
                  block.call
                ensure
                  role[:primary] = was
                end
              end
              -> { role[:primary] }
            end

            it "reads a successor's reference again, and looks it up, on the primary" do
              read_before = described_class.find(successor.id)
              described_class.by_refresh_token(plain_refresh_token)
              on_primary = track_primary_role
              reads = []
              subscriber = lambda do |*, payload|
                reads << on_primary.call if payload[:sql].include?('"previous_refresh_token" FROM')
              end
              lookups = []
              allow(described_class).to receive(:by_previous_refresh_token).and_wrap_original do |original, *args|
                lookups << on_primary.call
                original.call(*args)
              end

              ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
                read_before.revoke_previous_refresh_token!
              end

              expect(reads).to eq([true])
              # The first lookup, by the reference as read, and the second.
              expect(lookups).to eq([true, true])
              expect(access_token.reload).to be_revoked
            end

            # The first lookup already read the primary, so the same reference
            # would miss again.
            it "does not look an unchanged reference up again after a miss" do
              read_after = described_class.find(successor.id)
              access_token.destroy!
              lookups = 0
              allow(described_class).to receive(:by_previous_refresh_token).and_wrap_original do |original, *args|
                lookups += 1
                original.call(*args)
              end

              read_after.revoke_previous_refresh_token!

              expect(lookups).to eq(1)
              expect(successor.reload.previous_refresh_token).to eq("")
            end

            it "leaves the rest of a successor read before as it was" do
              read_before = described_class.find(successor.id)
              described_class.by_refresh_token(plain_refresh_token)
              read_before.scopes = "changed"

              read_before.revoke_previous_refresh_token!

              expect(read_before.scopes.to_s).to eq("changed")
            end

            it "revokes nothing once the successor's row is gone" do
              read_before = described_class.find(successor.id)
              described_class.by_refresh_token(plain_refresh_token)
              described_class.where(id: successor.id).delete_all

              expect { read_before.revoke_previous_refresh_token! }.not_to raise_error
              expect(access_token.reload).not_to be_revoked
            end

            # A concurrent first use clears the reference once it revoked the
            # token; a blank reference refers to nothing.
            it "does not look up a reference cleared meanwhile" do
              read_before = described_class.find(successor.id)
              successor.update_column(:previous_refresh_token, "")
              access_token.destroy
              blank = FactoryBot.create :access_token
              blank.update_column(:refresh_token, "")

              read_before.revoke_previous_refresh_token!

              expect(blank.reload).not_to be_revoked
            end

            it "updates the successor on the primary when writes are otherwise prevented" do
              config_is_set(:enable_multiple_database_roles, true)

              ActiveRecord::Base.while_preventing_writes do
                described_class.by_refresh_token(plain_refresh_token)
              end

              expect(access_token.reload.refresh_token).not_to eq(plain_refresh_token)
              expect(successor.reload.previous_refresh_token).to eq(access_token.refresh_token)
            end

            # Inside a transaction whose caller carries on past the error, the
            # upgrade must not be committed without the successor's update.
            it "keeps the token's plain value when updating the successor fails" do
              allow(described_class).to receive(:default_scoped).and_wrap_original do |original, *args, **options|
                original.call(*args, **options).tap do |scope|
                  allow(scope).to receive(:where).and_call_original
                  allow(scope).to receive(:where).with(previous_refresh_token: plain_refresh_token)
                    .and_raise(ActiveRecord::StatementInvalid, "successor update failed")
                end
              end

              error = nil
              described_class.transaction do
                described_class.by_refresh_token(plain_refresh_token)
              rescue ActiveRecord::StatementInvalid => e
                error = e
              end

              expect(error).to be_present
              expect(access_token.reload.refresh_token).to eq(plain_refresh_token)
            end
          end
        end

        # Moving from one hashing strategy to another: the stored value, and
        # the successors' references to it, are digests of the older one.
        context "with an older hashing strategy as the fallback" do
          let(:stored_before) { Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_refresh_token) }
          let(:successor) do
            FactoryBot.create :access_token, previous_refresh_token: stored_before
          end

          before do
            newer_hash = Class.new(Doorkeeper::SecretStoring::Base) do
              def self.transform_secret(plain_secret)
                ::Digest::SHA512.hexdigest(plain_secret)
              end

              def self.allows_restoring_secrets?
                false
              end
            end
            stub_const("NewerHash", newer_hash)
            successor
            Doorkeeper.configure do
              orm DOORKEEPER_ORM
              hash_token_secrets using: "NewerHash", fallback: "Doorkeeper::SecretStoring::Sha256Hash"
            end
            access_token.update_column(:refresh_token, stored_before)
            allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(true)
          end

          it_behaves_like "a link to the token kept across its upgrade"
        end
      end
    end
  end

  describe "refresh_token_scopes" do
    it "records the access token scope as the granted scope when a refresh token is generated" do
      token = FactoryBot.create :access_token, use_refresh_token: true, scopes: "public write"

      expect(token.refresh_token_scopes_string).to eq("public write")
      expect(token.refresh_token_scopes).to eq(%i[public write])
      expect(token.reload.refresh_token_scopes).to eq(%i[public write])
    end

    it "keeps a granted scope given explicitly, wider than the access token scope" do
      token = FactoryBot.create :access_token,
                                use_refresh_token: true,
                                scopes: "public",
                                refresh_token_scopes: "public write"

      expect(token.scopes).to eq(%i[public])
      expect(token.refresh_token_scopes).to eq(%i[public write])
    end

    it "normalizes the stored value like scopes=" do
      token = FactoryBot.build :access_token
      token.refresh_token_scopes = %w[write public]
      expect(token.refresh_token_scopes_string).to eq("write public")

      token.refresh_token_scopes = Doorkeeper::OAuth::Scopes.from_string("public  write")
      expect(token.refresh_token_scopes_string).to eq("public write")
    end

    it "is not recorded for a token issued without a refresh token" do
      token = FactoryBot.create :access_token, scopes: "public write"

      expect(token.refresh_token_scopes_string).to be_nil
    end

    it "follows the access token scope when it changes between validation and save" do
      token = FactoryBot.build :access_token, use_refresh_token: true, scopes: "public write"
      token.valid?
      expect(token.refresh_token_scopes_string).to eq("public write")

      token.scopes = "public"
      token.save!

      expect(token.refresh_token_scopes_string).to eq("public")
      expect(token.reload.refresh_token_scopes).to eq(%i[public])
    end

    it "keeps an explicitly given granted scope when the access token scope changes before save" do
      token = FactoryBot.build :access_token,
                               use_refresh_token: true,
                               scopes: "public write",
                               refresh_token_scopes: "public write"
      token.valid?

      token.scopes = "public"
      token.save!

      expect(token.scopes).to eq(%i[public])
      expect(token.reload.refresh_token_scopes).to eq(%i[public write])
    end

    it "treats an explicitly blank granted scope as not given" do
      token = FactoryBot.build :access_token, use_refresh_token: true, scopes: "public write"
      token.refresh_token_scopes = ""
      token.save!

      expect(token.reload.refresh_token_scopes_string).to eq("public write")
    end

    it "falls back to the access token scope when nothing is stored" do
      token = FactoryBot.create :access_token, use_refresh_token: true, scopes: "public write"
      token.update_column(:refresh_token_scopes, nil)

      expect(token.reload.refresh_token_scopes).to eq(%i[public write])
    end

    context "without the refresh_token_scopes column" do
      before do
        allow(described_class).to receive(:refresh_token_scopes_supported?).and_return(false)
      end

      it "reports the access token scope and leaves the column alone" do
        token = FactoryBot.create :access_token, use_refresh_token: true, scopes: "public write"

        expect(token.refresh_token_scopes_string).to be_nil
        expect(token.refresh_token_scopes).to eq(%i[public write])
        expect(token[:refresh_token_scopes]).to be_nil
      end

      it "ignores an assigned refresh token scope instead of writing the missing column" do
        token = FactoryBot.create(
          :access_token,
          use_refresh_token: true, scopes: "public write", refresh_token_scopes: "public",
        )

        expect(token.refresh_token_scopes).to eq(%i[public write])
        expect(token[:refresh_token_scopes]).to be_nil
      end
    end
  end

  describe "refresh token revocation" do
    def keep_previous_access_token
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
        revoke_previous_access_token_on_refresh false
      end
    end

    describe ".refresh_token_revoked_at_supported?" do
      it "is true when the refresh_token_revoked_at column exists" do
        expect(described_class.refresh_token_revoked_at_supported?).to be(true)
      end

      it "is false when the column is absent" do
        allow(described_class).to receive(:column_names)
          .and_return(described_class.column_names - ["refresh_token_revoked_at"])

        expect(described_class.refresh_token_revoked_at_supported?).to be(false)
      end
    end

    describe ".previous_access_token_kept_on_refresh?" do
      it "is false by default even though the column exists" do
        expect(described_class.previous_access_token_kept_on_refresh?).to be(false)
      end

      it "is true when the option is disabled and the column exists" do
        keep_previous_access_token

        expect(described_class.previous_access_token_kept_on_refresh?).to be(true)
      end

      it "is false when the option is disabled but the column is absent" do
        keep_previous_access_token
        allow(described_class).to receive(:refresh_token_revoked_at_supported?).and_return(false)

        expect(described_class.previous_access_token_kept_on_refresh?).to be(false)
      end
    end

    # The check the refresh_token grant makes; reuse_access_token and
    # introspection make it too.
    describe ".refresh_token_transition_over?" do
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      around { |example| Timecop.freeze { example.run } }

      before do
        allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(true)
        config_is_set(:refresh_token_transition_period, 60)
      end

      def exchange(token, at:)
        FactoryBot.create(
          :access_token,
          use_refresh_token: true,
          previous_refresh_token: token.refresh_token,
          created_at: at,
        )
      end

      it "is false for a refresh token exchanged within the transition period" do
        exchange(token, at: Time.now.utc - 59)

        expect(described_class.refresh_token_transition_over?(token)).to be(false)
      end

      it "is true for one exchanged longer ago, its successor unused" do
        exchange(token, at: Time.now.utc - 61)

        expect(described_class.refresh_token_transition_over?(token)).to be(true)
      end

      it "is false for one exchanged long ago without a transition period" do
        config_is_set(:refresh_token_transition_period, nil)
        exchange(token, at: Time.now.utc - 3600)

        expect(described_class.refresh_token_transition_over?(token)).to be(false)
      end

      it "reads the primary database when multiple database roles are enabled" do
        config_is_set(:enable_multiple_database_roles, true)
        exchange(token, at: Time.now.utc - 61)

        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_call_original
        expect(described_class.refresh_token_transition_over?(token)).to be(true)
      end
    end

    describe "#refresh_token_revoked?" do
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      it "is false for a token that was never revoked" do
        expect(token).not_to be_refresh_token_revoked
      end

      it "is true for a revoked record without a refresh token revocation time (no backfill needed)" do
        token.revoke

        expect(token.refresh_token_revoked_at).to be_nil
        expect(token).to be_refresh_token_revoked
      end

      it "is true when only the refresh token was revoked, while the access token stays accessible" do
        token.update_column(:refresh_token_revoked_at, 1.minute.ago)

        expect(token).to be_refresh_token_revoked
        expect(token).not_to be_revoked
        expect(token).to be_accessible
      end

      it "is false while the refresh token revocation time is in the future" do
        token.update_column(:refresh_token_revoked_at, 1.minute.from_now)

        expect(token).not_to be_refresh_token_revoked
      end

      it "does not depend on the current value of the option" do
        token.update_column(:refresh_token_revoked_at, 1.minute.ago)

        expect(Doorkeeper.config.revoke_previous_access_token_on_refresh).to be(true)
        expect(token).to be_refresh_token_revoked
      end

      it "follows #revoked? when the column is absent" do
        allow(described_class).to receive(:refresh_token_revoked_at_supported?).and_return(false)

        expect(token).not_to be_refresh_token_revoked
        token.revoke
        expect(token).to be_refresh_token_revoked
      end
    end

    describe "#revoke_refresh_token" do
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      context "when the previous access token is kept on refresh" do
        before { keep_previous_access_token }

        it "revokes the refresh token and leaves the access token accessible" do
          token.revoke_refresh_token
          token.reload

          expect(token).to be_refresh_token_revoked
          expect(token.refresh_token_revoked_at).to be_present
          expect(token.revoked_at).to be_nil
          expect(token).to be_accessible
        end

        it "uses the given clock" do
          clock = class_double(Time, now: Time.utc(2026, 1, 1))

          token.revoke_refresh_token(clock)

          expect(token.reload.refresh_token_revoked_at).to eq(Time.utc(2026, 1, 1))
        end

        it "writes through the primary database role when multiple database roles are enabled" do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            use_refresh_token
            revoke_previous_access_token_on_refresh false
            enable_multiple_database_roles
          end

          expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_call_original

          token.revoke_refresh_token
          expect(token.reload).to be_refresh_token_revoked
        end

        it "does nothing when the refresh token is already revoked" do
          token.update_column(:refresh_token_revoked_at, 1.hour.ago)

          expect { token.revoke_refresh_token }.not_to(change { token.reload.refresh_token_revoked_at })
        end

        it "does nothing when the whole record is already revoked" do
          token.revoke

          token.revoke_refresh_token

          expect(token.reload.refresh_token_revoked_at).to be_nil
        end

        it "keeps the refresh token revoked after the option is turned back on" do
          token.revoke_refresh_token

          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            use_refresh_token
          end

          expect(token.reload).to be_refresh_token_revoked
        end

        it "lets #revoke still revoke the whole record" do
          token.revoke_refresh_token
          token.revoke

          expect(token.reload).to be_revoked
          expect(token).not_to be_accessible
        end
      end

      it "revokes the whole record by default" do
        token.revoke_refresh_token
        token.reload

        expect(token).to be_revoked
        expect(token.refresh_token_revoked_at).to be_nil
      end

      it "revokes the whole record when the option is disabled but the column is absent" do
        keep_previous_access_token
        allow(described_class).to receive(:refresh_token_revoked_at_supported?).and_return(false)

        token.revoke_refresh_token
        token.reload

        expect(token).to be_revoked
        expect(token[:refresh_token_revoked_at]).to be_nil
      end
    end
  end

  describe "refresh token family" do
    describe ".refresh_token_family_supported?" do
      it "is true when the refresh_token_family_id column exists" do
        expect(described_class.refresh_token_family_supported?).to be(true)
      end

      it "is false when the column is absent" do
        allow(described_class).to receive(:column_names)
          .and_return(described_class.column_names - ["refresh_token_family_id"])

        expect(described_class.refresh_token_family_supported?).to be(false)
      end
    end

    describe ".revoke_refresh_token_family" do
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      it "revokes nothing when the family identifier is blank" do
        expect(described_class.revoke_refresh_token_family(nil, token.application_id)).to be_nil
        expect(described_class.revoke_refresh_token_family("", token.application_id)).to be_nil
        expect(token.reload).not_to be_revoked
      end

      it "revokes nothing without the refresh_token_family_id column" do
        allow(described_class).to receive(:refresh_token_family_supported?).and_return(false)

        expect(described_class.revoke_refresh_token_family(token[:refresh_token_family_id], token.application_id)).to be_nil
        expect(token.reload).not_to be_revoked
      end
    end

    describe "assignment" do
      it "starts a family when a refresh token is generated" do
        token = FactoryBot.create :access_token, use_refresh_token: true

        expect(token.refresh_token_family_id).to be_present
        expect(token.reload.refresh_token_family_id).to eq(token.refresh_token_family_id)
      end

      it "gives tokens issued separately different families" do
        application = FactoryBot.create :application
        first = FactoryBot.create :access_token, application: application, use_refresh_token: true
        second = FactoryBot.create :access_token, application: application, use_refresh_token: true

        expect(first.refresh_token_family_id).not_to eq(second.refresh_token_family_id)
      end

      it "has no family without a refresh token" do
        token = FactoryBot.create :access_token

        expect(token.refresh_token_family_id).to be_nil
      end

      it "keeps a family given explicitly" do
        token = FactoryBot.create :access_token, use_refresh_token: true, refresh_token_family_id: "family"

        expect(token.reload.refresh_token_family_id).to eq("family")
      end

      it "keeps the same family across validations of a new record" do
        token = FactoryBot.build :access_token, use_refresh_token: true
        token.valid?
        family_id = token.refresh_token_family_id
        token.save!

        expect(family_id).to be_present
        expect(token.reload.refresh_token_family_id).to eq(family_id)
      end

      context "without the refresh_token_family_id column" do
        before do
          allow(described_class).to receive(:refresh_token_family_supported?).and_return(false)
        end

        it "starts no family and reports none" do
          token = FactoryBot.create :access_token, use_refresh_token: true

          expect(token.refresh_token_family_id).to be_nil
          expect(token[:refresh_token_family_id]).to be_nil
        end

        it "ignores a family given explicitly" do
          token = FactoryBot.create :access_token, use_refresh_token: true, refresh_token_family_id: "family"

          expect(token.refresh_token_family_id).to be_nil
          expect(token[:refresh_token_family_id]).to be_nil
        end
      end
    end

    describe "#ensure_refresh_token_family_id!" do
      let(:token) { FactoryBot.create :access_token, use_refresh_token: true }

      it "returns the family the record already has" do
        expect { token.ensure_refresh_token_family_id! }.not_to(change { token.reload.refresh_token_family_id })
        expect(token.ensure_refresh_token_family_id!).to eq(token.refresh_token_family_id)
      end

      context "when the record predates the column" do
        before { token.update_column(:refresh_token_family_id, nil) }

        it "gives it a family and persists it" do
          family_id = token.ensure_refresh_token_family_id!

          expect(family_id).to be_present
          expect(token.refresh_token_family_id).to eq(family_id)
          expect(token).not_to be_changed
          expect(token.reload.refresh_token_family_id).to eq(family_id)
        end

        it "continues the family a concurrent refresh gave it meanwhile" do
          described_class.where(id: token.id).update_all(refresh_token_family_id: "winner")

          expect(token.ensure_refresh_token_family_id!).to eq("winner")
          expect(token.reload.refresh_token_family_id).to eq("winner")
        end

        # Read from a lagging replica, the family just written would come
        # back empty and the chain would go on without it.
        it "writes the family and reads it back through the primary database role" do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            enable_multiple_database_roles
          end

          expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).twice.and_call_original

          expect(token.ensure_refresh_token_family_id!).to be_present
        end
      end

      it "starts no family for a record without a refresh token" do
        token = FactoryBot.create :access_token

        expect(token.ensure_refresh_token_family_id!).to be_nil
        expect(token.reload.refresh_token_family_id).to be_nil
      end

      it "does nothing without the column" do
        token.update_column(:refresh_token_family_id, nil)
        allow(described_class).to receive(:refresh_token_family_supported?).and_return(false)

        expect(token.ensure_refresh_token_family_id!).to be_nil
        expect(token.reload[:refresh_token_family_id]).to be_nil
      end
    end

    describe "#revoke_refresh_token_family" do
      let(:application) { FactoryBot.create :application }
      let(:resource_owner) { FactoryBot.create :resource_owner }
      let(:attributes) do
        {
          application: application,
          resource_owner_id: resource_owner.id,
          resource_owner_type: resource_owner.class.name,
          use_refresh_token: true,
        }
      end

      let!(:first) { FactoryBot.create :access_token, attributes }
      let!(:second) do
        FactoryBot.create :access_token, attributes.merge(refresh_token_family_id: first.refresh_token_family_id)
      end
      let!(:third) do
        FactoryBot.create :access_token, attributes.merge(refresh_token_family_id: first.refresh_token_family_id)
      end
      let!(:other_family) { FactoryBot.create :access_token, attributes }

      it "revokes every record of the family, whichever member it is called on" do
        second.revoke_refresh_token_family

        expect(second).to be_revoked
        expect([first, second, third].map(&:reload)).to all(be_revoked)
      end

      # One write revokes the family, this record included, so that a
      # failure can never leave a family partially revoked.
      it "revokes the record with the same revocation time as the rest of its family" do
        second.revoke_refresh_token_family

        times = [first, second, third].map { |token| token.reload.revoked_at }
        expect(times.uniq.size).to eq(1)
        expect(second.revoked_at).to eq(times.first)
      end

      it "revokes the rest of the family when the record itself is already revoked" do
        third.update_column(:revoked_at, Time.utc(2026, 1, 1))

        third.revoke_refresh_token_family

        expect(third.reload.revoked_at).to eq(Time.utc(2026, 1, 1))
        expect([first, second].map(&:reload)).to all(be_revoked)
      end

      it "leaves the other families of the same application and resource owner alone" do
        third.revoke_refresh_token_family

        expect(other_family.reload).not_to be_revoked
      end

      it "never reaches a record of another application, even with the same family identifier" do
        foreign = FactoryBot.create :access_token,
                                    use_refresh_token: true,
                                    refresh_token_family_id: first.refresh_token_family_id

        third.revoke_refresh_token_family

        expect(foreign.reload).not_to be_revoked
      end

      it "keeps the revocation time of records that were already revoked" do
        first.update_column(:revoked_at, Time.utc(2026, 1, 1))

        third.revoke_refresh_token_family

        expect(first.reload.revoked_at).to eq(Time.utc(2026, 1, 1))
      end

      # Another request can revoke the family after the record was read: the
      # write then leaves the earlier revocation time of its row alone, and
      # the record must not report a later one.
      it "leaves the record with the revocation time of its row when the family was revoked meanwhile" do
        earlier = Time.utc(2026, 1, 1)
        described_class.find(first.id).revoke_refresh_token_family(class_double(Time, now: earlier))

        third.revoke_refresh_token_family(class_double(Time, now: Time.utc(2026, 1, 2)))

        expect(third.revoked_at).to eq(earlier)
        expect(third).not_to be_changed
        expect(third.reload.revoked_at).to eq(earlier)
      end

      # `#revoked?` reads a revocation time in the future as not revoked yet,
      # and `#revoke` revokes such a record right away; so does the family.
      it "revokes a record whose revocation time is still in the future right away" do
        first.update_column(:revoked_at, 1.day.from_now)
        expect(first).not_to be_revoked

        third.revoke_refresh_token_family

        expect(first.reload).to be_revoked
      end

      it "uses the given clock" do
        clock = class_double(Time, now: Time.utc(2026, 1, 2))

        third.revoke_refresh_token_family(clock)

        expect([first, second, third].map { |token| token.reload.revoked_at }).to all(eq(Time.utc(2026, 1, 2)))
      end

      it "revokes the record alone when it has no family" do
        third.update_column(:refresh_token_family_id, nil)

        third.revoke_refresh_token_family

        expect(third.reload).to be_revoked
        expect([first, second].map(&:reload)).to all(satisfy { |token| !token.revoked? })
      end

      it "revokes the record alone without the refresh_token_family_id column" do
        allow(described_class).to receive(:refresh_token_family_supported?).and_return(false)

        third.revoke_refresh_token_family

        expect(third.reload).to be_revoked
        expect([first, second].map(&:reload)).to all(satisfy { |token| !token.revoked? })
      end

      it "writes through the primary database role when multiple database roles are enabled" do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          enable_multiple_database_roles
        end

        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).at_least(:once).and_call_original

        third.revoke_refresh_token_family
        expect([first, second, third].map(&:reload)).to all(be_revoked)
      end

      # .revoke_all_for works on the application and resource owner, a
      # superset of their families: it takes every family down, while a
      # family revocation never widens to it.
      it "is contained in what .revoke_all_for revokes" do
        described_class.revoke_all_for(application.id, resource_owner)

        expect([first, second, third, other_family].map(&:reload)).to all(be_revoked)
        expect { other_family.revoke_refresh_token_family }.not_to(change { other_family.reload.revoked_at })
      end
    end

    # Giving a record its family and revoking a family are `update_all`s that
    # go past the record they are called on. They have to find its row by the
    # primary key the host app configured, and to keep the record in step
    # with an optimistic locking column, which `update_all` bumps on its own.
    describe "on an access tokens table of another shape" do
      def create_access_tokens_table(name, **options)
        ActiveRecord::Base.connection.create_table(name, **options) do |t|
          yield t
          t.integer :resource_owner_id
          t.string :resource_owner_type
          t.integer :application_id
          t.string :token, null: false
          t.string :refresh_token
          t.integer :expires_in
          t.datetime :revoked_at
          t.datetime :created_at, null: false
          t.string :scopes
          t.string :refresh_token_family_id
        end
      end

      # Named, since the `application` association cannot be read on an
      # anonymous class.
      def access_token_model(name, table, &definition)
        model = Class.new(::ActiveRecord::Base) do
          include Doorkeeper::Orm::ActiveRecord::Mixins::AccessToken
          self.table_name = table
        end
        model.class_eval(&definition) if definition
        stub_const(name, model)
      end

      let(:application) { FactoryBot.create :application }
      let(:attributes) { { application_id: application.id, use_refresh_token: true, expires_in: 7200 } }

      shared_examples "family writes that find the row of the record" do
        # Another record that predates the column: the write must not reach it.
        before { bystander.update_column(:refresh_token_family_id, nil) }

        it "gives a record that predates the column its family, and no other record" do
          token.update_column(:refresh_token_family_id, nil)

          family_id = token.ensure_refresh_token_family_id!

          expect(family_id).to be_present
          expect(token).not_to be_changed
          expect(model.where(refresh_token_family_id: family_id).count).to eq(1)
          expect(model.find(token.id).refresh_token_family_id).to eq(family_id)
        end

        it "revokes the family of the record and reads its revocation time back" do
          token.revoke_refresh_token_family

          expect(token).to be_revoked
          expect(token).not_to be_changed
          expect(token.revoked_at).to eq(model.find(token.id).revoked_at)
          expect(model.find(bystander.id)).not_to be_revoked
        end
      end

      context "when the primary key is not id" do
        before do
          create_access_tokens_table(:oauth_access_tokens_keyed, id: false) do |t|
            t.string :token_key, null: false, primary_key: true
          end
        end

        after do
          ActiveRecord::Base.connection.drop_table(:oauth_access_tokens_keyed)
        end

        let(:model) do
          access_token_model("KeyedAccessToken", "oauth_access_tokens_keyed") { self.primary_key = "token_key" }
        end
        let(:token) { model.create!(attributes.merge(token_key: "first")) }
        let(:bystander) { model.create!(attributes.merge(token_key: "second")) }

        it_behaves_like "family writes that find the row of the record"
      end

      # A primary key can also name several columns, which Active Record
      # answers with as an array — supported since Rails 7.1.
      context "when the primary key is composed of several columns",
              if: ActiveRecord.version >= Gem::Version.new("7.1") do
        before do
          create_access_tokens_table(:oauth_access_tokens_composite, id: false) do |t|
            t.integer :shop_id, null: false
            t.integer :seq, null: false
          end
        end

        after do
          ActiveRecord::Base.connection.drop_table(:oauth_access_tokens_composite)
        end

        let(:model) do
          access_token_model("CompositeAccessToken", "oauth_access_tokens_composite") do
            self.primary_key = %i[shop_id seq]
          end
        end
        let(:token) { model.create!(attributes.merge(shop_id: 1, seq: 1)) }
        let(:bystander) { model.create!(attributes.merge(shop_id: 1, seq: 2)) }

        it_behaves_like "family writes that find the row of the record"
      end

      context "when the table has an optimistic locking column" do
        before do
          create_access_tokens_table(:oauth_access_tokens_locked) do |t|
            t.integer :lock_version, default: 0, null: false
          end
        end

        after do
          ActiveRecord::Base.connection.drop_table(:oauth_access_tokens_locked)
        end

        let(:model) { access_token_model("LockedAccessToken", "oauth_access_tokens_locked") }
        let(:token) { model.create!(attributes) }

        # A concurrent request saving +record+ after the row was read for the
        # family write and just before the write itself: the second trip to
        # the primary.
        def save_just_before_the_write(record, **changes)
          calls = 0
          allow(model).to receive(:with_primary_role).and_wrap_original do |original, &block|
            record.update!(changes) if (calls += 1) == 2
            original.call(&block)
          end
        end

        describe "#ensure_refresh_token_family_id!" do
          before { token.update_column(:refresh_token_family_id, nil) }

          it "bumps the lock version on the row and the record alike" do
            token.ensure_refresh_token_family_id!

            expect(token.lock_version).to eq(1)
            expect(token).not_to be_changed
            expect(model.find(token.id).lock_version).to eq(1)
            expect { token.update!(scopes: "public") }.not_to raise_error
          end

          it "lets an unrelated unsaved change be saved afterwards" do
            token.expires_in = 60

            token.ensure_refresh_token_family_id!

            expect { token.save! }.not_to raise_error
            expect(model.find(token.id).expires_in).to eq(60)
          end

          # The record was stale before the call, which wrote nothing: the
          # version on the row is not this call's to take over.
          it "continues the family a concurrent refresh gave it first, and leaves the record stale" do
            in_flight = model.find(token.id)
            family_id = token.ensure_refresh_token_family_id!

            expect(in_flight.ensure_refresh_token_family_id!).to eq(family_id)
            expect { in_flight.update!(scopes: "public") }.to raise_error(ActiveRecord::StaleObjectError)
          end

          it "leaves the record stale when its row was written by someone else too" do
            in_flight = model.find(token.id)
            token.update!(scopes: "public")

            expect(in_flight.ensure_refresh_token_family_id!).to be_present
            expect { in_flight.update!(expires_in: 60) }.to raise_error(ActiveRecord::StaleObjectError)
          end

          # The row is one version ahead, as after this call's own write, but
          # the write skipped it: the version is that of the concurrent save.
          it "does not save over a concurrent save that set the family together with another attribute" do
            in_flight = model.find(token.id)
            token.update!(refresh_token_family_id: "winner", scopes: "public")

            expect(in_flight.ensure_refresh_token_family_id!).to eq("winner")
            expect { in_flight.update!(scopes: "write") }.to raise_error(ActiveRecord::StaleObjectError)
            expect(model.find(token.id).scopes.to_s).to eq("public")
          end

          it "does not save over such a save that lands between the read of the row and the write" do
            in_flight = model.find(token.id)
            save_just_before_the_write(token, refresh_token_family_id: "winner", scopes: "public")

            expect(in_flight.ensure_refresh_token_family_id!).to eq("winner")
            expect { in_flight.update!(scopes: "write") }.to raise_error(ActiveRecord::StaleObjectError)
            expect(model.find(token.id).scopes.to_s).to eq("public")
          end
        end

        describe "#revoke_refresh_token_family" do
          it "bumps the lock version on the row and the record alike" do
            token.revoke_refresh_token_family

            expect(token.lock_version).to eq(1)
            expect(token).not_to be_changed
            expect(model.find(token.id).lock_version).to eq(1)
            expect { token.update!(scopes: "public") }.not_to raise_error
          end

          it "lets an unrelated unsaved change be saved afterwards" do
            token.expires_in = 60

            token.revoke_refresh_token_family

            expect { token.save! }.not_to raise_error
            expect(model.find(token.id).expires_in).to eq(60)
          end

          # The record was stale before the call, which wrote nothing to its
          # row: the version on the row is not this call's to take over.
          it "reads back when a concurrent request revoked the family first, and leaves the record stale" do
            in_flight = model.find(token.id)
            token.revoke_refresh_token_family

            in_flight.revoke_refresh_token_family

            expect(in_flight.revoked_at).to eq(model.find(token.id).revoked_at)
            expect { in_flight.update!(scopes: "public") }.to raise_error(ActiveRecord::StaleObjectError)
          end

          it "leaves the record stale when its row was written by someone else too" do
            in_flight = model.find(token.id)
            token.update!(scopes: "public")

            in_flight.revoke_refresh_token_family

            expect(model.find(token.id)).to be_revoked
            expect { in_flight.update!(expires_in: 60) }.to raise_error(ActiveRecord::StaleObjectError)
          end

          # The row is one version ahead, as after this call's own write, but
          # the write skipped it: the version is that of the concurrent save.
          it "does not save over a concurrent save that revoked the record together with another attribute" do
            in_flight = model.find(token.id)
            token.update!(revoked_at: Time.now.utc, scopes: "public")

            in_flight.revoke_refresh_token_family

            expect { in_flight.update!(scopes: "write") }.to raise_error(ActiveRecord::StaleObjectError)
            expect(model.find(token.id).scopes.to_s).to eq("public")
          end

          it "does not save over such a save that lands between the read of the row and the write" do
            in_flight = model.find(token.id)
            save_just_before_the_write(token, revoked_at: 1.minute.ago, scopes: "public")

            in_flight.revoke_refresh_token_family

            expect { in_flight.update!(scopes: "write") }.to raise_error(ActiveRecord::StaleObjectError)
            expect(model.find(token.id).scopes.to_s).to eq("public")
          end
        end
      end
    end
  end

  describe "validations" do
    it "is valid without resource_owner_id" do
      # For client credentials flow
      access_token.resource_owner_id = nil
      expect(access_token).to be_valid
    end

    it "is valid without application_id" do
      # For resource owner credentials flow
      access_token.application_id = nil
      expect(access_token).to be_valid
    end
  end

  describe "#same_credential?" do
    context "with default parameters" do
      let(:resource_owner) { FactoryBot.create(:resource_owner) }
      let(:resource_owner_id) { resource_owner.id }
      let(:application) { FactoryBot.create :application }
      let(:default_attributes) do
        {
          application: application,
          resource_owner_id: resource_owner_id,
          resource_owner_type: resource_owner.class.name,
        }
      end
      let(:access_token1) { FactoryBot.create :access_token, default_attributes }

      context "when the second token has the same owner and same app" do
        let(:access_token2) { FactoryBot.create :access_token, default_attributes }

        it "success" do
          expect(access_token1).to be_same_credential(access_token2)
        end
      end

      context "when the second token has same owner and different app" do
        let(:other_application) { FactoryBot.create :application }
        let(:access_token2) do
          FactoryBot.create :access_token,
                            application: other_application,
                            resource_owner_id: resource_owner_id,
                            resource_owner_type: resource_owner.class.name
        end

        it "fails" do
          expect(access_token1).not_to be_same_credential(access_token2)
        end
      end

      context "when the second token has different owner and different app" do
        let(:other_application) { FactoryBot.create :application }
        let(:access_token2) do
          FactoryBot.create :access_token,
                            application: other_application,
                            resource_owner_id: resource_owner.id + 1
        end

        it "fails" do
          expect(access_token1).not_to be_same_credential(access_token2)
        end
      end

      context "when the second token has different owner and same app" do
        let(:access_token2) do
          FactoryBot.create :access_token,
                            application: application,
                            resource_owner_id: resource_owner.id + 1
        end

        it "fails" do
          expect(access_token1).not_to be_same_credential(access_token2)
        end
      end
    end
  end

  describe "#acceptable?" do
    context "when token is not accessible" do
      let(:token) { FactoryBot.create(:access_token, created_at: 6.hours.ago) }

      it "returns false" do
        expect(token.acceptable?(nil)).to be false
      end
    end

    context "when token has the incorrect scopes" do
      let(:token) { FactoryBot.create(:access_token) }

      it "returns false" do
        expect(token.acceptable?(["public"])).to be false
      end
    end

    context "when token is acceptable with the correct scopes" do
      let(:token) do
        token = FactoryBot.create(:access_token)
        token[:scopes] = "public"
        token
      end

      it "returns true" do
        expect(token.acceptable?(["public"])).to be true
      end
    end
  end

  describe ".revoke_all_for" do
    let(:resource_owner) { FactoryBot.create :resource_owner }
    let(:application)    { FactoryBot.create :application }
    let(:default_attributes) do
      {
        application: application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      }
    end

    it "revokes all tokens for given application and resource owner" do
      FactoryBot.create :access_token, default_attributes
      described_class.revoke_all_for(application.id, resource_owner)
      expect(described_class.all).to all(be_revoked)
    end

    it "matches application" do
      access_token_for_different_app = FactoryBot.create(
        :access_token,
        default_attributes.merge(application: FactoryBot.create(:application)),
      )

      described_class.revoke_all_for(application.id, resource_owner)

      expect(access_token_for_different_app.reload).not_to be_revoked
    end

    it "matches resource owner" do
      access_token_for_different_owner = FactoryBot.create(
        :access_token,
        default_attributes.merge(resource_owner_id: resource_owner.id + 1),
      )

      described_class.revoke_all_for(application.id, resource_owner)

      expect(access_token_for_different_owner.reload).not_to be_revoked
    end
  end

  # ORM extensions are free to override `find_access_token_in_batches` and
  # `authorized_tokens_for`, so the shared lookup answers nil for a missing
  # relation rather than raising.
  describe ".find_matching_token" do
    it "returns nil when there is no relation to search" do
      scopes = Doorkeeper::OAuth::Scopes.from_string("public")

      expect(described_class.find_matching_token(nil, nil, nil, scopes)).to be_nil
    end

    context "with candidate tokens spread over several batches" do
      let(:application) { FactoryBot.create :application }
      let(:resource_owner) { FactoryBot.create :resource_owner }
      let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public write") }
      let(:relation) { described_class.authorized_tokens_for(application.id, resource_owner) }

      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          token_lookup_batch_size 2
        end
        default_scopes_exist(*scopes.all)
      end

      def create_token(**attributes)
        FactoryBot.create :access_token, application: application, resource_owner_id: resource_owner.id,
                                         resource_owner_type: resource_owner.class.name,
                                         scopes: scopes.to_s, **attributes
      end

      it "returns the newest matching token, wherever its batch comes" do
        create_token(created_at: 3.days.ago)
        newest = create_token(created_at: 1.hour.ago)
        create_token(created_at: 2.days.ago)
        create_token(created_at: 1.day.ago)
        create_token(scopes: "public")

        expect(described_class.find_matching_token(relation, application, nil, scopes)).to eq(newest)
      end

      it "returns the first token found among matching tokens created at the same time" do
        created_at = 1.day.ago.change(usec: 0)
        first = create_token(created_at: created_at)
        create_token(created_at: created_at)
        create_token(created_at: created_at)

        expect(described_class.find_matching_token(relation, application, nil, scopes)).to eq(first)
      end

      it "ignores unrelated candidates with nil created_at and keeps the first when matching tokens have nil created_at" do
        matched = create_token(created_at: 1.day.ago)
        unrelated_nil = double("Token", scopes: Doorkeeper::OAuth::Scopes.from_string("public"), created_at: nil)
        allow(described_class).to receive(:find_access_token_in_batches).and_yield([matched, unrelated_nil])

        expect(described_class.find_matching_token(relation, application, nil, scopes)).to eq(matched)

        first_nil = double("Token", scopes: scopes, created_at: nil)
        second_nil = double("Token", scopes: scopes, created_at: nil)
        allow(described_class).to receive(:find_access_token_in_batches).and_yield([first_nil, second_nil])

        expect(described_class.find_matching_token(relation, application, nil, scopes)).to eq(first_nil)
      end

      it "raises when only one of two matching tokens has created_at" do
        matched = create_token(created_at: 1.day.ago)
        matching_nil = double("Token", scopes: scopes, created_at: nil)
        allow(described_class).to receive(:find_access_token_in_batches).and_yield([matched, matching_nil])

        expect do
          described_class.find_matching_token(relation, application, nil, scopes)
        end.to raise_error(ArgumentError, "comparison of NilClass with #{matched.created_at.class} failed")
      end

      it "returns nil when scopes is nil and no tokens exist" do
        expect(described_class.find_matching_token(relation, application, nil, nil)).to be_nil
      end

      it "validates the requested scopes once rather than for each candidate" do
        3.times { create_token }
        expect(Doorkeeper::OAuth::Helpers::ScopeChecker).to receive(:valid?).once.and_call_original

        expect(described_class.find_matching_token(relation, application, nil, scopes)).to be_present
      end

      it "returns nil without loading any token when the requested scopes are invalid" do
        invalid_scopes = Doorkeeper::OAuth::Scopes.from_string("public admin")
        create_token(scopes: invalid_scopes.to_s)
        expect(described_class).not_to receive(:find_access_token_in_batches)

        expect(described_class.find_matching_token(relation, application, nil, invalid_scopes)).to be_nil
      end

      it "only calls the filter block for candidates newer than the current match" do
        older = create_token(created_at: 2.days.ago)
        newer = create_token(created_at: 1.day.ago)
        create_token(created_at: 3.days.ago)
        filtered = []

        token = described_class.find_matching_token(relation, application, nil, scopes) do |candidate|
          filtered << candidate
        end

        expect(token).to eq(newer)
        expect(filtered).to eq([older, newer])
      end

      context "when the model overrides .scopes_match?" do
        let(:model) do
          superset_model = Class.new(described_class) do
            # Matches any token holding at least the requested scopes.
            def self.scopes_match?(token_scopes, param_scopes, _app_scopes)
              param_scopes.all? { |scope| token_scopes.exists?(scope) }
            end
          end
          stub_const("SupersetScopesAccessToken", superset_model)
        end
        let(:relation) { model.authorized_tokens_for(application.id, resource_owner) }

        it "calls the override with the token, requested and application scopes" do
          token = create_token(scopes: "public write")
          requested = Doorkeeper::OAuth::Scopes.from_string("public")
          expect(model).to receive(:scopes_match?).with(token.scopes, requested, application.scopes).and_call_original

          expect(model.find_matching_token(relation, application, nil, requested)).to have_attributes(id: token.id)
        end

        it "still lets the override decide when the requested scopes are not valid" do
          token = create_token(scopes: "public admin")
          requested = Doorkeeper::OAuth::Scopes.from_string("admin")

          expect(model.find_matching_token(relation, application, nil, requested)).to have_attributes(id: token.id)
        end
      end
    end
  end

  # `find_matching_token` reaches the stock `scopes_match?` only for nil
  # scopes, so these examples call the public method directly.
  describe ".scopes_match?" do
    let(:app_scopes) { Doorkeeper::OAuth::Scopes.from_string("public write") }

    def scopes(string)
      Doorkeeper::OAuth::Scopes.from_string(string)
    end

    it "matches when neither the token nor the request has scopes" do
      expect(described_class.scopes_match?(scopes(""), scopes(""), app_scopes)).to be(true)
    end

    it "matches the same scopes in any order when the application defines them" do
      expect(described_class.scopes_match?(scopes("public write"), scopes("write public"), app_scopes)).to be(true)
    end

    it "does not match when the token scopes differ from the requested ones" do
      expect(described_class.scopes_match?(scopes("public"), scopes("public write"), app_scopes)).to be(false)
    end

    it "does not match scopes the application does not define" do
      expect(described_class.scopes_match?(scopes("public admin"), scopes("public admin"), app_scopes)).to be(false)
    end

    it "checks the server scopes when the application defines none" do
      default_scopes_exist :public
      optional_scopes_exist :write

      expect(described_class.scopes_match?(scopes("public write"), scopes("public write"), nil)).to be(true)
      expect(described_class.scopes_match?(scopes("public admin"), scopes("public admin"), nil)).to be(false)
    end
  end

  describe ".matching_token_for" do
    let(:resource_owner)    { FactoryBot.create :resource_owner }
    let(:resource_owner_id) { resource_owner.id }
    let(:application)       { FactoryBot.create :application }
    let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public write") }
    let(:default_attributes) do
      {
        application: application,
        resource_owner_id: resource_owner_id,
        resource_owner_type: resource_owner.class.name,
        scopes: scopes.to_s,
      }
    end

    before do
      default_scopes_exist(*scopes.all)
    end

    it "returns only one token" do
      token = FactoryBot.create :access_token, default_attributes
      last_token = described_class.matching_token_for(application, resource_owner, scopes)
      expect(last_token).to eq(token)
    end

    it "accepts scopes given as a String" do
      token = FactoryBot.create :access_token, default_attributes
      expect(described_class.matching_token_for(application, resource_owner, "write public")).to eq(token)
    end

    it "preserves empty-scope matching for an empty String" do
      token = FactoryBot.create :access_token, default_attributes.merge(scopes: "")
      expect(described_class.matching_token_for(application, resource_owner, "")).to eq(token)
    end

    it "rejects String scopes containing tab, carriage return, or newline" do
      FactoryBot.create :access_token, default_attributes
      FactoryBot.create :access_token, default_attributes.merge(scopes: "")

      ["write\tpublic", "write\rpublic", "write\npublic", "\t", "\r", "\n"].each do |invalid_scope_str|
        expect(described_class.matching_token_for(application, resource_owner, invalid_scope_str)).to be_nil
      end
    end

    it "accepts nil as resource owner" do
      token = FactoryBot.create :access_token,
                                default_attributes.merge(resource_owner_id: nil, resource_owner_type: nil)
      last_token = described_class.matching_token_for(application, nil, scopes)
      expect(last_token).to eq(token)
    end

    it "excludes revoked tokens" do
      FactoryBot.create :access_token, default_attributes.merge(revoked_at: 1.day.ago)
      last_token = described_class.matching_token_for(application, resource_owner_id, scopes)
      expect(last_token).to be_nil
    end

    it "excludes expired tokens when include_expired is false" do
      FactoryBot.create :access_token, default_attributes.merge(expires_in: 2, created_at: 10.seconds.ago)
      last_token = described_class.matching_token_for(
        application, resource_owner_id, scopes, include_expired: false,
      )
      expect(last_token).to be_nil
    end

    it "matches a clientless token when application is nil" do
      token = FactoryBot.create :clientless_access_token,
                                resource_owner_id: resource_owner_id,
                                resource_owner_type: resource_owner.class.name,
                                scopes: scopes.to_s

      expect(described_class.matching_token_for(nil, resource_owner_id, scopes)).to eq(token)
    end

    it "applies the additional filter block" do
      token = FactoryBot.create :access_token, default_attributes

      rejected = described_class.matching_token_for(application, resource_owner_id, scopes) do |candidate|
        candidate.refresh_token.present?
      end
      expect(rejected).to be_nil

      accepted = described_class.matching_token_for(application, resource_owner_id, scopes) do |candidate|
        candidate.refresh_token.blank?
      end
      expect(accepted).to eq(token)
    end

    it "excludes tokens with a different application" do
      FactoryBot.create :access_token, default_attributes.merge(application: FactoryBot.create(:application))
      last_token = described_class.matching_token_for(application, resource_owner_id, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with a different resource owner" do
      FactoryBot.create :access_token, default_attributes.merge(resource_owner_id: resource_owner.id + 1)
      last_token = described_class.matching_token_for(application, resource_owner_id, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with fewer scopes" do
      FactoryBot.create :access_token, default_attributes.merge(scopes: "public")
      last_token = described_class.matching_token_for(application, resource_owner_id, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with different scopes" do
      FactoryBot.create :access_token, default_attributes.merge(scopes: "public email")
      last_token = described_class.matching_token_for(application, resource_owner, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with additional scopes" do
      FactoryBot.create :access_token, default_attributes.merge(scopes: "public write email")
      last_token = described_class.matching_token_for(application, resource_owner, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with scopes that are not present in server scopes" do
      FactoryBot.create :access_token, default_attributes.merge(
        application: application, scopes: "public read",
      )
      last_token = described_class.matching_token_for(application, resource_owner, scopes)
      expect(last_token).to be_nil
    end

    it "excludes tokens with scopes that are not present in application scopes" do
      application = FactoryBot.create :application, scopes: "private read"
      FactoryBot.create :access_token, default_attributes.merge(
        application: application,
      )
      last_token = described_class.matching_token_for(application, resource_owner, scopes)
      expect(last_token).to be_nil
    end

    it "does not match token if empty scope requested and token/app scopes present" do
      application = FactoryBot.create :application, scopes: "sample:scope"
      app_params = {
        application_id: application.id, scopes: "sample:scope",
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      }
      FactoryBot.create :access_token, app_params
      empty_scopes = Doorkeeper::OAuth::Scopes.from_string("")
      last_token = described_class.matching_token_for(application, resource_owner.id, empty_scopes)
      expect(last_token).to be_nil
    end

    it "matches token if empty scope requested and no token scopes present" do
      empty_scopes = Doorkeeper::OAuth::Scopes.from_string("")
      token = FactoryBot.create :access_token, default_attributes.merge(scopes: empty_scopes)
      last_token = described_class.matching_token_for(application, resource_owner.id, empty_scopes)
      expect(last_token).to eq(token)
    end

    it "returns the last matching token" do
      FactoryBot.create :access_token, default_attributes.merge(created_at: 1.day.ago)
      matching_token = FactoryBot.create :access_token, default_attributes
      FactoryBot.create :access_token, default_attributes.merge(scopes: "public")

      last_token = described_class.matching_token_for(application, resource_owner_id, scopes)
      expect(last_token).to eq(matching_token)
    end

    context "when custom access token attributes are used" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          custom_access_token_attributes [:tenant_name]
        end
        default_scopes_exist(*scopes.all)
      end

      let(:custom_attributes) { { tenant_name: "Me" } }

      it "returns a token when attributes match" do
        token = FactoryBot.create :access_token, default_attributes.merge(custom_attributes)
        last_token = described_class.matching_token_for(
          application, resource_owner, scopes, custom_attributes: custom_attributes,
        )
        expect(last_token).to eq(token)
      end

      it "does not return a token if attributes don't match" do
        FactoryBot.create :access_token, default_attributes.merge(custom_attributes)
        last_token = described_class.matching_token_for(application, resource_owner, scopes, custom_attributes: { tenant_id: "different" })
        expect(last_token).to be_nil
      end

      it "ignores custom attributes if a nil value is passed" do
        token = FactoryBot.create :access_token, default_attributes.merge(custom_attributes)
        last_token = described_class.matching_token_for(application, resource_owner, scopes, custom_attributes: nil)
        expect(last_token).to eq(token)
      end

      it "does not return a token with custom attributes if an empty hash is passed" do
        FactoryBot.create :access_token, default_attributes.merge(custom_attributes)
        last_token = described_class.matching_token_for(application, resource_owner, scopes, custom_attributes: {})
        expect(last_token).to be_nil
      end

      it "returns a token without custom attributes if an empty hash is passed" do
        token = FactoryBot.create :access_token, default_attributes
        last_token = described_class.matching_token_for(application, resource_owner, scopes, custom_attributes: {})
        expect(last_token).to eq(token)
      end
    end
  end

  describe ".find_or_create_for" do
    let(:resource_owner)    { FactoryBot.create :resource_owner }
    let(:application)       { FactoryBot.create :application }
    let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public write") }

    context "when reuse_access_token is enabled and custom access token attributes are used" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          reuse_access_token
          custom_access_token_attributes [:tenant_name]
        end
        default_scopes_exist(*scopes.all)
      end

      let!(:tenant_token) do
        described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
          tenant_name: "Me",
        )
      end

      it "does not reuse a token that has custom attributes when the request has none" do
        token = described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
        )

        expect(token).not_to eq(tenant_token)
        expect(token.custom_attributes[:tenant_name]).to be_nil
      end

      it "reuses a token when the custom attributes match" do
        token = described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
          tenant_name: "Me",
        )

        expect(token).to eq(tenant_token)
      end

      it "reuses a token without custom attributes when the request has none" do
        plain_token = described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
        )

        token = described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
        )

        expect(token).to eq(plain_token)
        expect(token).not_to eq(tenant_token)
      end

      it "does not reuse a token when the request has different custom attributes" do
        token = described_class.find_or_create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          expires_in: 2.hours,
          use_refresh_token: false,
          tenant_name: "Other",
        )

        expect(token).not_to eq(tenant_token)
        expect(token.custom_attributes[:tenant_name]).to eq("Other")
      end
    end
  end

  describe ".find_or_create_for" do
    let(:resource_owner) { FactoryBot.create :resource_owner }
    let(:application)    { FactoryBot.create :application, scopes: "public write" }
    let(:scopes)         { Doorkeeper::OAuth::Scopes.from_string("public write") }
    let(:default_attributes) do
      {
        application_id: application.id,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        scopes: scopes.to_s,
      }
    end

    before do
      default_scopes_exist(*scopes.all)
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        reuse_access_token
      end
    end

    context "when the request expects a refresh token" do
      it "reuses a matching token that already has a refresh token" do
        existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true)

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
          expect(token).to eq(existing)
        end.not_to(change { described_class.count })
      end

      it "does not reuse a matching token that has no refresh token" do
        existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: false)

        token = nil
        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
        end.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
        expect(token.plaintext_refresh_token).to be_present
      end
    end

    context "when a matching token has its refresh token revoked on its own" do
      let!(:existing) do
        FactoryBot.create(:access_token, default_attributes.merge(use_refresh_token: true)).tap do |token|
          token.update_column(:refresh_token_revoked_at, 1.minute.ago)
        end
      end

      it "does not reuse it for a request that expects a refresh token" do
        expect(existing).to be_accessible

        token = nil
        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
        end.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
        expect(token).not_to be_refresh_token_revoked
      end

      it "reuses an older matching token whose refresh token is still usable" do
        older = FactoryBot.create :access_token, default_attributes.merge(
          use_refresh_token: true, created_at: 1.minute.ago,
        )

        token = described_class.find_or_create_for(
          application: application, resource_owner: resource_owner,
          scopes: scopes, use_refresh_token: true,
        )

        expect(token).to eq(older)
      end

      it "reuses it again once the column is gone" do
        allow(described_class).to receive(:refresh_token_revoked_at_supported?).and_return(false)

        token = described_class.find_or_create_for(
          application: application, resource_owner: resource_owner,
          scopes: scopes, use_refresh_token: true,
        )

        expect(token).to eq(existing)
      end
    end

    context "when a matching token's refresh token was exchanged longer ago than the transition period" do
      let!(:existing) { FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true) }

      before do
        allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(true)
        config_is_set(:refresh_token_transition_period, 60)
        # The successor belongs to another application, so it is no candidate.
        FactoryBot.create(
          :access_token, use_refresh_token: true, previous_refresh_token: existing.refresh_token,
                         created_at: Time.now.utc - 61,
        )
      end

      it "issues a token instead of reusing it" do
        token = nil
        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
        end.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
      end

      it "asks only the chosen token, not every candidate" do
        FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true, created_at: 1.minute.ago)
        expect(described_class).to receive(:refresh_token_transition_over?).once.with(existing).and_call_original

        described_class.find_or_create_for(
          application: application, resource_owner: resource_owner,
          scopes: scopes, use_refresh_token: true,
        )
      end
    end

    context "when the request does not expect a refresh token" do
      it "reuses a matching token that has no refresh token" do
        existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: false)

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: false,
          )
          expect(token).to eq(existing)
        end.not_to(change { described_class.count })
      end

      it "does not reuse a matching token that has a refresh token" do
        existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true)
        expect(existing.refresh_token).to be_present

        token = nil
        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: false,
          )
        end.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
        expect(token.plaintext_refresh_token).to be_blank
      end
    end

    context "when the newest matching token does not satisfy the refresh token requirement" do
      it "reuses an older matching token that carries the expected refresh token" do
        older = FactoryBot.create :access_token,
                                  default_attributes.merge(use_refresh_token: true, created_at: 1.hour.ago)
        FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: false)

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
          expect(token).to eq(older)
        end.not_to(change { described_class.count })
      end

      it "reuses an older matching token without a refresh token when none is expected" do
        older = FactoryBot.create :access_token,
                                  default_attributes.merge(use_refresh_token: false, created_at: 1.hour.ago)
        FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true)

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: false,
          )
          expect(token).to eq(older)
        end.not_to(change { described_class.count })
      end
    end

    # RFC 6749 §6: a refresh token carries the scope of the grant it was
    # issued for. A token narrowed on refresh keeps the wider granted scope
    # on its refresh token, so it must not be reused for a grant of the
    # narrower scope only.
    context "when a matching token's refresh token was granted a wider scope" do
      let(:narrowed_attributes) do
        default_attributes.merge(
          scopes: "public", refresh_token_scopes: "public write", use_refresh_token: true,
        )
      end
      let(:requested_scopes) { Doorkeeper::OAuth::Scopes.from_string("public") }

      it "does not reuse it for a grant of the narrower scope" do
        narrowed = FactoryBot.create :access_token, narrowed_attributes

        token = nil
        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: requested_scopes, use_refresh_token: true,
          )
        end.to(change { described_class.count }.by(1))

        expect(token).not_to eq(narrowed)
        expect(token.scopes).to eq(%i[public])
        expect(token.refresh_token_scopes).to eq(%i[public])
      end

      it "reuses an older matching token whose refresh token carries the granted scope" do
        older = FactoryBot.create :access_token,
                                  default_attributes.merge(scopes: "public", use_refresh_token: true, created_at: 1.hour.ago)
        FactoryBot.create :access_token, narrowed_attributes

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: requested_scopes, use_refresh_token: true,
          )
          expect(token).to eq(older)
        end.not_to(change { described_class.count })
      end

      it "reuses a matching token without a refresh token regardless of its stored granted scope" do
        existing = FactoryBot.create :access_token, default_attributes.merge(scopes: "public")
        existing.update_column(:refresh_token_scopes, "public write")

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: requested_scopes, use_refresh_token: false,
          )
          expect(token).to eq(existing)
        end.not_to(change { described_class.count })
      end

      it "reuses a matching row that predates the refresh_token_scopes migration" do
        existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true)
        existing.update_column(:refresh_token_scopes, nil)

        expect do
          token = described_class.find_or_create_for(
            application: application, resource_owner: resource_owner,
            scopes: scopes, use_refresh_token: true,
          )
          expect(token).to eq(existing)
        end.not_to(change { described_class.count })
      end

      context "without the refresh_token_scopes column" do
        before do
          allow(described_class).to receive(:refresh_token_scopes_supported?).and_return(false)
        end

        it "matches on the access token scope alone" do
          existing = FactoryBot.create :access_token, default_attributes.merge(use_refresh_token: true)

          expect do
            token = described_class.find_or_create_for(
              application: application, resource_owner: resource_owner,
              scopes: scopes, use_refresh_token: true,
            )
            expect(token).to eq(existing)
          end.not_to(change { described_class.count })
        end
      end
    end

    # A token handed out again is issued to the client as much as a new one,
    # so one that would outlive the cap public_client_access_token_expires_in
    # puts on a public client (issued before the cap was configured, or while
    # the application was confidential) is not reused.
    context "when public_client_access_token_expires_in is configured" do
      before do
        config_is_set(:public_client_access_token_expires_in, 10.minutes)
        application.update!(confidential: false)
      end

      def find_or_create_token
        described_class.find_or_create_for(
          application: application, resource_owner: resource_owner,
          scopes: scopes, expires_in: 10.minutes, use_refresh_token: false,
        )
      end

      it "does not reuse a never-expiring token for a public client" do
        existing = FactoryBot.create :access_token, default_attributes.merge(expires_in: nil)

        token = nil
        expect { token = find_or_create_token }.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
        expect(token.expires_in).to eq(600)
      end

      it "does not reuse a token with more lifetime left than the cap for a public client" do
        existing = FactoryBot.create :access_token, default_attributes.merge(expires_in: 1.day)

        token = nil
        expect { token = find_or_create_token }.to(change { described_class.count }.by(1))

        expect(token).not_to eq(existing)
      end

      it "reuses a token that fits under the cap" do
        existing = FactoryBot.create :access_token, default_attributes.merge(expires_in: 10.minutes)

        expect { expect(find_or_create_token).to eq(existing) }.not_to(change { described_class.count })
      end

      it "reuses an older matching token that fits under the cap" do
        older = FactoryBot.create :access_token,
                                  default_attributes.merge(expires_in: 10.minutes, created_at: 1.minute.ago)
        FactoryBot.create :access_token, default_attributes.merge(expires_in: nil)

        expect { expect(find_or_create_token).to eq(older) }.not_to(change { described_class.count })
      end

      it "reuses a never-expiring token for a confidential client" do
        application.update!(confidential: true)
        existing = FactoryBot.create :access_token, default_attributes.merge(expires_in: nil)

        expect { expect(find_or_create_token).to eq(existing) }.not_to(change { described_class.count })
      end
    end
  end

  describe "#as_json" do
    let(:token) { FactoryBot.create(:access_token) }
    let(:token_hash) do
      {
        resource_owner_id: token.resource_owner_id,
        scope: token.scopes,
        expires_in: token.expires_in_seconds,
        application: { uid: token.application.uid },
        created_at: token.created_at.to_i,
      }
    end

    it "returns as_json hash" do
      hash = token_hash

      if Doorkeeper.configuration.polymorphic_resource_owner?
        hash[:resource_owner_type] = token.resource_owner_type
      end

      expect(token.as_json).to match(hash)
    end

    describe "#not_expired" do
      let(:resource_owner) { FactoryBot.create(:doorkeeper_testing_user) }
      let(:application) { FactoryBot.create(:application) }

      let(:attrs) { { resource_owner_id: resource_owner.id, application_id: application.id } }

      let!(:active_token1) { FactoryBot.create(:access_token, attrs.merge(expires_in: 2000)) }
      let!(:active_token2) { FactoryBot.create(:access_token, attrs.merge(expires_in: 2)) }
      let!(:active_token3) { FactoryBot.create(:access_token, attrs.merge(expires_in: 10, created_at: Time.current - 5.seconds)) }
      let!(:active_token4) { FactoryBot.create(:access_token, attrs.merge(expires_in: nil)) }
      let!(:not_active_token1) { FactoryBot.create(:access_token, attrs.merge(expires_in: 2, created_at: Time.current - 2.seconds)) }
      let!(:not_active_token2) { FactoryBot.create(:access_token, attrs.merge(expires_in: 10, created_at: Time.current - 12.seconds)) }
      let!(:not_active_token3) { FactoryBot.create(:access_token, attrs.merge(expires_in: 10_000, revoked_at: Time.current)) }

      before do
        Timecop.freeze(Time.current)
      end

      after do
        Timecop.return
      end

      it "returns only non expired tokens" do
        expired_tokens = described_class.not_expired
        expect(expired_tokens.size).to be(4)
        expect(expired_tokens).to contain_exactly(active_token1, active_token2, active_token3, active_token4)
      end
    end
  end

  describe ".create_for with read replica support" do
    let(:application) { FactoryBot.create(:application) }
    let(:resource_owner) { FactoryBot.create(:resource_owner) }
    let(:scopes) { Doorkeeper::OAuth::Scopes.from_string("public") }

    context "when handle_read_write_roles is enabled" do
      before do
        Doorkeeper.configure do
          orm :active_record
          enable_multiple_database_roles
        end
      end

      it "creates token using primary database role" do
        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_call_original

        token = described_class.create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
        )

        expect(token).to be_persisted
        expect(token.application).to eq(application)
        expect(token.resource_owner_id).to eq(resource_owner.id)
      end
    end

    context "when enable_multiple_database_roles is disabled" do
      before do
        Doorkeeper.configure do
          orm :active_record
          # enable_multiple_database_roles is disabled by default
        end
      end

      it "creates token without explicit role switching" do
        expect(ActiveRecord::Base).not_to receive(:connected_to)

        token = described_class.create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
        )

        expect(token).to be_persisted
      end
    end
  end

  describe ".revoke_all_for with read replica support" do
    let(:application) { FactoryBot.create(:application) }
    let(:resource_owner) { FactoryBot.create(:resource_owner) }

    before do
      FactoryBot.create(:access_token, application: application, resource_owner_id: resource_owner.id)
    end

    context "when handle_read_write_roles is enabled" do
      before do
        Doorkeeper.configure do
          orm :active_record
          enable_multiple_database_roles
        end
      end

      it "revokes tokens using primary database role" do
        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_call_original

        described_class.revoke_all_for(application.id, resource_owner)
      end
    end
  end

  describe ".not_expired when expiration time math is not supported" do
    it "warns and returns the relation unfiltered" do
      allow(described_class).to receive(:supports_expiration_time_math?).and_return(false)
      expect(Kernel).to receive(:warn).with(Doorkeeper::Models::ExpirationTimeSqlMath::WARNING_MESSAGE)

      expired_token = FactoryBot.create(:access_token, expires_in: 2, created_at: 10.seconds.ago)

      expect(described_class.not_expired).to include(expired_token)
    end
  end

  describe "#revoke" do
    it "revokes the refresh token it was exchanged for while unused" do
      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: previous.refresh_token)

      token.revoke

      expect(token.reload).to be_revoked
      expect(previous.reload).to be_revoked
      expect(token.previous_refresh_token).to eq("")
    end

    # The reference is cleared at once, so the first use of this token before
    # its own revocation time would no longer reach the previous one.
    it "revokes the refresh token it was exchanged for at once when this one is revoked for a later time" do
      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: previous.refresh_token)

      token.revoke(class_double(Time, now: 1.day.from_now))

      expect(token.reload).not_to be_revoked
      expect(previous.reload).to be_revoked
    end
  end

  describe "#revoke_previous_refresh_token!" do
    it "does nothing when refresh tokens are not revoked on use" do
      allow(described_class).to receive(:refresh_token_revoked_on_use?).and_return(false)
      token = FactoryBot.create(:access_token, previous_refresh_token: "previous")

      token.revoke_previous_refresh_token!

      expect(token.reload.previous_refresh_token).to eq("previous")
    end

    it "revokes the record of the previous refresh token" do
      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: previous.refresh_token)

      token.revoke_previous_refresh_token!

      expect(previous.reload).to be_revoked
      expect(previous.refresh_token_revoked_at).to be_nil
      expect(token.reload.previous_refresh_token).to eq("")
    end

    it "revokes only the previous refresh token when the previous access token is kept on refresh" do
      Doorkeeper.configure do
        orm DOORKEEPER_ORM
        use_refresh_token
        revoke_previous_access_token_on_refresh false
      end

      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: previous.refresh_token)

      token.revoke_previous_refresh_token!

      expect(previous.reload).to be_refresh_token_revoked
      expect(previous).to be_accessible
      expect(token.reload.previous_refresh_token).to eq("")
    end

    # While a deploy turns a fallback strategy on, a process that already
    # has it can upgrade the reference after one without it read the record.
    it "looks a reference upgraded meanwhile up again without a fallback strategy" do
      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: "stale")
      described_class.where(id: token.id).update_all(previous_refresh_token: previous.refresh_token)

      token.revoke_previous_refresh_token!

      expect(previous.reload).to be_revoked
      expect(token.reload.previous_refresh_token).to eq("")
    end

    it "clears the attribute even when the previous token no longer exists" do
      token = FactoryBot.create(:access_token, previous_refresh_token: "vanished")

      token.revoke_previous_refresh_token!

      expect(token.reload.previous_refresh_token).to eq("")
    end

    # The reference is cleared whatever the lookup finds, so a replica that has
    # not caught up must not answer it. The test database has no reading role:
    # any query left on it raises.
    it "finds the previous token on the primary when multiple database roles are enabled" do
      config_is_set(:enable_multiple_database_roles, true)
      previous = FactoryBot.create(:access_token, use_refresh_token: true)
      token = FactoryBot.create(:access_token, previous_refresh_token: previous.refresh_token)

      ActiveRecord::Base.connected_to(role: :reading) { token.revoke_previous_refresh_token! }

      expect(previous.reload).to be_revoked
      expect(token.reload.previous_refresh_token).to eq("")
    end

    # ORM extensions reimplement the model mixins without the multiple database
    # roles support of the ActiveRecord one, so the attribute has to be cleared
    # without `with_primary_role` too.
    it "clears the attribute on an ORM without primary role support" do
      token = FactoryBot.create(:access_token, previous_refresh_token: "previous")
      allow(token.class).to receive(:respond_to?).and_call_original
      allow(token.class).to receive(:respond_to?).with(:with_primary_role).and_return(false)

      token.revoke_previous_refresh_token!

      expect(token.reload.previous_refresh_token).to eq("")
    end
  end

  describe "#revoke with read replica support" do
    let(:token) { FactoryBot.create(:access_token) }

    context "when handle_read_write_roles is enabled" do
      before do
        Doorkeeper.configure do
          orm :active_record
          enable_multiple_database_roles
        end
      end

      it "revokes token using primary database role" do
        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_call_original

        token.revoke
        expect(token).to be_revoked
      end
    end

    context "when enable_multiple_database_roles is disabled" do
      before do
        Doorkeeper.configure do
          orm :active_record
          # enable_multiple_database_roles is disabled by default
        end
      end

      it "revokes token without explicit role switching" do
        expect(ActiveRecord::Base).not_to receive(:connected_to)

        token.revoke
        expect(token).to be_revoked
      end
    end
  end
end
