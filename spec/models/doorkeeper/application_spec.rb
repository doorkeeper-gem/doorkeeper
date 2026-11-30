# frozen_string_literal: true

require "spec_helper"
require "bcrypt"

RSpec.describe Doorkeeper::Application do
  let(:new_application) { FactoryBot.build(:application) }
  let(:owner) { FactoryBot.build_stubbed(:doorkeeper_testing_user) }

  let(:uid) { SecureRandom.hex(8) }
  let(:secret) { SecureRandom.hex(8) }

  it "is invalid without a name" do
    new_application.name = nil
    expect(new_application).not_to be_valid
  end

  it "is invalid without determining confidentiality" do
    new_application.confidential = nil
    expect(new_application).not_to be_valid
  end

  it "generates uid on create" do
    expect(new_application.uid).to be_nil
    new_application.save
    expect(new_application.uid).not_to be_nil
  end

  it "generates uid on create if an empty string" do
    new_application.uid = ""
    new_application.save
    expect(new_application.uid).not_to be_blank
  end

  it "generates uid on create unless one is set" do
    new_application.uid = uid
    new_application.save
    expect(new_application.uid).to eq(uid)
  end

  it "is invalid without uid" do
    new_application.save
    new_application.uid = nil
    expect(new_application).not_to be_valid
  end

  it "checks uniqueness of uid" do
    app1 = FactoryBot.create(:application)
    app2 = FactoryBot.create(:application)
    app2.uid = app1.uid
    expect(app2).not_to be_valid
  end

  it "expects database to throw an error when uids are the same" do
    app1 = FactoryBot.create(:application)
    app2 = FactoryBot.create(:application)
    app2.uid = app1.uid
    expect { app2.save!(validate: false) }.to raise_error(uniqueness_error)
  end

  it "generate secret on create" do
    expect(new_application.secret).to be_nil
    new_application.save
    expect(new_application.secret).not_to be_nil
  end

  it "generate secret on create if is blank string" do
    new_application.secret = ""
    new_application.save
    expect(new_application.secret).not_to be_blank
  end

  it "generate secret on create unless one is set" do
    new_application.secret = secret
    new_application.save
    expect(new_application.secret).to eq(secret)
  end

  it "is invalid without secret" do
    new_application.save
    new_application.secret = nil
    expect(new_application).not_to be_valid
  end

  it "is valid without secret if client is public" do
    new_application.confidential = false
    new_application.secret = nil
    expect(new_application).to be_valid
  end

  it "keeps generating a secret for a public client when the secret column cannot be inspected" do
    columns = described_class.columns.reject { |column| column.name == "secret" }
    allow(described_class).to receive(:columns).and_return(columns)
    new_application.confidential = false
    new_application.secret = nil

    expect(new_application).to be_valid
    expect(new_application.secret).to be_present
  end

  it "generates a secret using a custom object" do
    module CustomGeneratorArgs
      def self.generate
        "custom_application_secret"
      end
    end

    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      application_secret_generator "CustomGeneratorArgs"
    end

    expect(new_application.secret).to be_nil
    new_application.save
    expect(new_application.secret).to eq("custom_application_secret")
  end

  describe "#authorized_tokens" do
    it "returns non-revoked tokens only" do
      application = FactoryBot.create(:application)
      active_token = FactoryBot.create(:access_token, application: application)
      FactoryBot.create(:access_token, application: application, revoked_at: 1.hour.ago)

      expect(application.authorized_tokens).to eq([active_token])
    end
  end

  it "raises an error when the configured secret generator is not found" do
    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      application_secret_generator "UnknownSecretGenerator"
    end

    expect { new_application.save }.to raise_error(
      Doorkeeper::Errors::TokenGeneratorNotFound, /UnknownSecretGenerator/,
    )
  end

  it "raises an error when the secret generator does not respond to generate" do
    stub_const("InvalidSecretGenerator", Class.new)

    Doorkeeper.configure do
      orm DOORKEEPER_ORM
      application_secret_generator "InvalidSecretGenerator"
    end

    expect { new_application.save }.to raise_error(
      Doorkeeper::Errors::UnableToGenerateToken, /does not respond to/,
    )
  end

  # Regression for #1831: `Doorkeeper::Models::Ownership` is included only
  # when `enable_application_owner?` is set at include time. When the feature
  # is off (the default), the `:owner` association must NOT be declared, so
  # the model never exposes an owner reflection on schemas that don't carry
  # the owner columns (the confusing side effect reported in #1831).
  context "when application_owner is not enabled (default)" do
    it "leaves the application valid without an owner" do
      expect(Doorkeeper.config.enable_application_owner?).to be(false)
      expect(Doorkeeper.config.confirm_application_owner?).to be(false)
      expect(new_application).to be_valid
    end

    it "does not declare the :owner presence validator" do
      expect(new_application).not_to respond_to(:validate_owner?)
      new_application.valid?
      expect(new_application.errors[:owner]).to be_empty
    end

    it "does not declare the belongs_to :owner association" do
      expect(described_class.reflect_on_association(:owner)).to be_nil
      expect(new_application).not_to respond_to(:owner)
      expect(new_application.save).to be(true)
      expect(new_application.errors[:owner]).to be_empty
    end
  end

  context "when application_owner is enabled" do
    # `enable_application_owner` is a load-time switch: the owner association
    # is wired into the model when its class is defined. We build the model
    # after enabling the feature so the include-time gate sees it on, rather
    # than reconfiguring the already-loaded `Doorkeeper::Application`.
    let(:owner_application_class) { build_application_model }
    let(:new_application) { owner_application_class.new(FactoryBot.attributes_for(:application)) }

    context "when application owner is not required" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          enable_application_owner
        end
      end

      it "is valid given valid attributes" do
        expect(new_application).to be_valid
      end
    end

    context "when application owner is required" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          enable_application_owner confirmation: true
        end
      end

      it "is invalid without an owner" do
        expect(new_application).not_to be_valid
      end

      it "is valid with an owner" do
        new_application.owner = owner
        expect(new_application).to be_valid
      end
    end
  end

  describe "redirect URI" do
    context "when grant flows allow blank redirect URI" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[password client_credentials]
        end
      end

      it "is valid without redirect_uri" do
        new_application.save
        new_application.redirect_uri = nil
        expect(new_application).to be_valid
      end
    end

    context "when grant flows require redirect URI" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[password client_credentials authorization_code]
        end
      end

      it "is invalid without redirect_uri" do
        new_application.save
        new_application.redirect_uri = nil
        expect(new_application).not_to be_valid
      end
    end

    context "when blank URI option disabled" do
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          grant_flows %w[password client_credentials]
          allow_blank_redirect_uri false
        end
      end

      it "is invalid without redirect_uri" do
        new_application.save
        new_application.redirect_uri = nil
        expect(new_application).not_to be_valid
      end
    end
  end

  context "with hashing enabled" do
    include_context "with application hashing enabled"
    let(:app) { FactoryBot.create :application }
    let(:default_strategy) { Doorkeeper::SecretStoring::Sha256Hash }

    it "uses SHA256 to avoid additional dependencies" do
      # Ensure token was generated
      app.validate
      expect(app.secret).to eq(default_strategy.transform_secret(app.plaintext_secret))
    end

    context "when bcrypt strategy is configured" do
      # In this text context, we have bcrypt loaded so `bcrypt_present?`
      # will always be true
      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          hash_application_secrets using: "Doorkeeper::SecretStoring::BCrypt"
        end
      end

      it "holds a volatile plaintext and BCrypt secret" do
        expect(app.secret_strategy).to eq Doorkeeper::SecretStoring::BCrypt
        expect(app.plaintext_secret).to be_a(String)
        expect(app.secret).not_to eq(app.plaintext_secret)
        expect { ::BCrypt::Password.create(app.secret) }.not_to raise_error
      end
    end

    it "does not fallback to plain lookup by default" do
      lookup = described_class.by_uid_and_secret(app.uid, app.secret)
      expect(lookup).to be_nil

      lookup = described_class.by_uid_and_secret(app.uid, app.plaintext_secret)
      expect(lookup).to eq(app)
    end

    context "with fallback enabled" do
      include_context "with token hashing and fallback lookup enabled"

      it "provides plain and hashed lookup" do
        lookup = described_class.by_uid_and_secret(app.uid, app.secret)
        expect(lookup).to eq(app)

        lookup = described_class.by_uid_and_secret(app.uid, app.plaintext_secret)
        expect(lookup).to eq(app)
      end
    end

    context "with application hashing fallback enabled" do
      include_context "with application hashing and fallback lookup enabled"

      let(:plain_secret) { "plain text secret" }

      before do
        # Simulate an application that was stored with a plain secret before hashing was enabled
        app.update_column(:secret, plain_secret)
      end

      it "upgrades a plain secret when falling back to it" do
        # Side-effect: This will automatically upgrade the secret
        expect(described_class).to receive(:upgrade_fallback_value).and_call_original
        lookup = described_class.by_uid_and_secret(app.uid, plain_secret)
        expect(lookup).to eq(app)

        # The secret should now be stored as a SHA256 hash
        app.reload
        expect(app.secret).not_to eq(plain_secret)
        expect(app.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))

        # Will find subsequently by hashing the secret
        lookup = described_class.by_uid_and_secret(app.uid, plain_secret)
        expect(lookup).to eq(app)
      end

      it "upgrades a plain secret when #secret_matches? falls back to it" do
        expect(described_class).to receive(:upgrade_fallback_value).and_call_original
        expect(app.secret_matches?(plain_secret)).to be(true)

        app.reload
        expect(app.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
      end

      # The conditional write below is implemented by the Active Record
      # mixin; other ORMs keep their historical unconditional write until
      # they implement the hook.
      if DOORKEEPER_ORM == :active_record
        # The upgrade is a write on a read path, decided from a value read
        # before the comparison, so the row can move underneath it.
        it "does not write the matched secret back over one replaced meanwhile" do
          in_flight = described_class.find(app.id)

          app.renew_secret
          app.save!
          new_secret = app.plaintext_secret

          expect(in_flight.secret_matches?(plain_secret)).to be(true)

          app.reload
          expect(app.secret_matches?(new_secret)).to be(true)
          expect(app.secret_matches?(plain_secret)).to be(false)
        end

        it "leaves the instance clean when the upgrade finds the row moved" do
          in_flight = described_class.find(app.id)
          app.update_column(:secret, Doorkeeper::SecretStoring::Sha256Hash.transform_secret("elsewhere"))

          in_flight.secret_matches?(plain_secret)

          expect(in_flight).not_to be_changed
          expect(in_flight.secret).to eq(plain_secret)
        end

        it "leaves the instance clean once the upgrade is written" do
          expect(app.secret_matches?(plain_secret)).to be(true)

          expect(app).not_to be_changed
        end

        # The upgrade happens on a read path, so it must not take unrelated
        # unsaved changes with it the way a `reload` would.
        it "keeps unrelated unsaved changes once the upgrade is written" do
          app.name = "renamed but not saved"

          expect(app.secret_matches?(plain_secret)).to be(true)

          expect(app.name).to eq("renamed but not saved")
          expect(app.changed_attributes.keys).to eq(%w[name])
          expect(app.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
        end

        # `#update` deferred to `record_timestamps`, so the write that
        # replaced it has to stamp `updated_at` on the same terms.
        it "leaves updated_at alone for a model that stamps its own timestamps" do
          stamped_at = app.reload.updated_at
          allow(described_class).to receive(:record_timestamps).and_return(false)

          expect(app.secret_matches?(plain_secret)).to be(true)

          app.reload
          expect(app.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
          expect(app.updated_at).to eq(stamped_at)
        end

        # `record_timestamps` can also be turned off on the instance alone,
        # which `#update` honored.
        it "leaves updated_at alone for an instance that turned its timestamps off" do
          stamped_at = app.reload.updated_at
          app.record_timestamps = false

          expect(app.secret_matches?(plain_secret)).to be(true)

          app.reload
          expect(app.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
          expect(app.updated_at).to eq(stamped_at)
        end

        # `#update` leaves a timestamp the caller had already changed to the
        # caller, so the upgrade neither writes over it nor marks it clean.
        it "keeps a pending updated_at change the caller had made" do
          stamped_at = app.reload.updated_at
          pending_at = stamped_at + 1.hour
          app.updated_at = pending_at

          expect(app.secret_matches?(plain_secret)).to be(true)

          expect(app.updated_at).to eq(pending_at)
          expect(app.changed_attributes.keys).to eq(%w[updated_at])
          expect(described_class.find(app.id).updated_at).to eq(stamped_at)
          expect(described_class.find(app.id).secret)
            .to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
        end

        # `#update` derived the columns to stamp from the model, so a model
        # keeping its timestamp in `updated_on` is stamped the same way.
        context "when the model keeps its timestamp in updated_on" do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_on) do |t|
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.datetime :updated_on
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_on)
          end

          let(:on_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_on"
            end
          end

          let(:on_app) do
            on_class.create!(name: "OnApp", redirect_uri: "https://example.com").tap do |record|
              record.update_column(:secret, plain_secret)
              record.update_column(:updated_on, 1.day.ago)
            end
          end

          it "stamps updated_on and brings the instance in step" do
            stamped_on = on_app.updated_on

            expect(on_app.secret_matches?(plain_secret)).to be(true)

            expect(on_app.updated_on).to be > stamped_on
            expect(on_app).not_to be_changed
            expect(on_class.find(on_app.id).updated_on).to eq(on_app.updated_on)
          end
        end

        # `#update` assigned the upgraded value, running a custom attribute
        # writer override; the conditional write has to persist what the
        # writer left on the instance, not the strategy's pre-writer value.
        context "when the model overrides the secret writer" do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_writer) do |t|
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.timestamps
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_writer)
          end

          let(:writer_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_writer"

              def secret=(value)
                super(value && "wrapped-#{value}")
              end
            end
          end

          let(:writer_app) do
            writer_class.create!(name: "WriterApp", redirect_uri: "https://example.com").tap do |record|
              record.update_column(:secret, plain_secret)
            end
          end

          it "persists the value the writer stored, in step with the instance" do
            expect(writer_app.secret_matches?(plain_secret)).to be(true)

            stored = writer_class.find(writer_app.id).read_attribute(:secret)
            expect(stored).to eq("wrapped-#{Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret)}")
            expect(writer_app.read_attribute(:secret)).to eq(stored)
            expect(writer_app).not_to be_changed
          end

          # A lost race must not leave the writer's transformation of the
          # matched value dirty on the instance — a later save would write
          # it over the secret that replaced the matched one.
          it "restores the matched value without re-running the writer on a lost race" do
            in_flight = writer_class.find(writer_app.id)
            writer_class.where(id: writer_app.id).update_all(secret: "renewed elsewhere")

            expect(in_flight.secret_matches?(plain_secret)).to be(true)

            expect(in_flight).not_to be_changed
            expect(in_flight.read_attribute(:secret)).to eq(plain_secret)

            in_flight.name = "still saveable"
            in_flight.save!
            expect(writer_class.find(writer_app.id).read_attribute(:secret)).to eq("renewed elsewhere")
          end
        end

        # A model with no primary key is documented to be left to the value
        # condition alone: the write reaches every row still holding the
        # matched secret.
        context "when the model has no primary key" do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_nopk, id: false) do |t|
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.timestamps
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_nopk)
          end

          let(:nopk_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_nopk"
              self.primary_key = nil
            end
          end

          it "upgrades every row still holding the matched secret" do
            nopk_class.create!(name: "NoPkOne", redirect_uri: "https://example.com")
            nopk_class.create!(name: "NoPkTwo", redirect_uri: "https://example.com")
            nopk_class.update_all(secret: plain_secret, updated_at: 1.day.ago)

            record = nopk_class.find_by(name: "NoPkOne")
            stamped_at = record.updated_at

            expect(record.secret_matches?(plain_secret)).to be(true)

            hashed = Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret)
            expect(nopk_class.where(secret: hashed).count).to eq(2)
            expect(record).not_to be_changed
            expect(record.read_attribute(:secret)).to eq(hashed)
            expect(nopk_class.find_by(name: "NoPkTwo").updated_at).to be > stamped_at
          end
        end

        # The conditional write is an `update_all`, which bumps an optimistic
        # locking column on its own and would leave the instance one version
        # behind — refused on its next save over a change already persisted.
        context "when the schema has an optimistic locking column" do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_locked) do |t|
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.integer :lock_version, default: 0, null: false
              t.timestamps
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_locked)
          end

          let(:locked_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_locked"
            end
          end

          let(:locked_app) do
            locked_class.create!(name: "LockedApp", redirect_uri: "https://example.com").tap do |record|
              record.update_column(:secret, plain_secret)
            end
          end

          it "bumps the lock version on the row and the instance alike" do
            expect(locked_app.secret_matches?(plain_secret)).to be(true)

            expect(locked_app.lock_version).to eq(1)
            expect(locked_app).not_to be_changed
            expect(locked_class.find(locked_app.id).lock_version).to eq(1)
          end

          it "lets an unrelated unsaved change be saved afterwards" do
            locked_app.name = "renamed but not saved"

            expect(locked_app.secret_matches?(plain_secret)).to be(true)

            expect { locked_app.save! }.not_to raise_error
            expect(locked_class.find(locked_app.id).name).to eq("renamed but not saved")
          end

          it "does not upgrade past a version the row no longer holds" do
            in_flight = locked_class.find(locked_app.id)
            locked_app.update!(name: "bumped elsewhere")

            expect(in_flight.secret_matches?(plain_secret)).to be(true)

            expect(in_flight.secret).to eq(plain_secret)
            expect(locked_class.find(locked_app.id).secret).to eq(plain_secret)
            expect(locked_class.find(locked_app.id).lock_version).to eq(1)
          end
        end

        # Row identity has to come from the configured primary key, not `id`.
        context "when the primary key is not id" do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_keyed, id: false) do |t|
              t.string :code, null: false, primary_key: true
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.timestamps
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_keyed)
          end

          let(:keyed_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_keyed"
              self.primary_key = "code"
            end
          end

          let(:keyed_app) do
            keyed_class.create!(code: "app-1", name: "KeyedApp", redirect_uri: "https://example.com").tap do |record|
              record.update_column(:secret, plain_secret)
            end
          end

          it "upgrades the row found by that key" do
            expect(keyed_app.secret_matches?(plain_secret)).to be(true)

            expect(keyed_class.find("app-1").secret)
              .to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
          end
        end

        # A primary key can also name several columns, which Active Record
        # answers with as an array — supported since Rails 7.1.
        context "when the primary key is composed of several columns",
                if: ActiveRecord.version >= Gem::Version.new("7.1") do
          before do
            ActiveRecord::Base.connection.create_table(:oauth_applications_composite, id: false) do |t|
              t.integer :shop_id, null: false
              t.integer :seq, null: false
              t.string :name, null: false
              t.string :uid, null: false
              t.string :secret
              t.text :redirect_uri
              t.string :scopes, default: "", null: false
              t.boolean :confidential, default: true, null: false
              t.timestamps
            end
          end

          after do
            ActiveRecord::Base.connection.drop_table(:oauth_applications_composite)
          end

          let(:composite_class) do
            Class.new(::ActiveRecord::Base) do
              include Doorkeeper::Orm::ActiveRecord::Mixins::Application
              self.table_name = "oauth_applications_composite"
              self.primary_key = %i[shop_id seq]
            end
          end

          let(:composite_app) do
            composite_class.create!(
              shop_id: 1, seq: 2, name: "CompositeApp", redirect_uri: "https://example.com",
            ).tap do |record|
              record.update_column(:secret, plain_secret)
            end
          end

          it "upgrades the row found by every column the key names" do
            expect(composite_app.secret_matches?(plain_secret)).to be(true)

            expect(composite_class.find([1, 2]).secret)
              .to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
          end
        end
      end

      it "performs the fallback upgrade through the primary database role" do
        # The upgrade writes during a lookup, which automatic role switching
        # may route to a read replica.
        config_is_set(:enable_multiple_database_roles, true)
        expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).and_yield

        expect(described_class.by_uid_and_secret(app.uid, plain_secret)).to eq(app)
        expect(app.reload.secret).to eq(Doorkeeper::SecretStoring::Sha256Hash.transform_secret(plain_secret))
      end
    end

    it "does not provide access to secret after loading" do
      lookup = described_class.by_uid_and_secret(app.uid, app.plaintext_secret)
      expect(lookup.plaintext_secret).to be_nil
    end
  end

  describe "destroy related models on cascade" do
    before do
      new_application.save
    end

    let(:resource_owner) { FactoryBot.create(:resource_owner) }

    it "destroys its access grants" do
      FactoryBot.create(
        :access_grant,
        application: new_application,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      )

      expect { new_application.destroy }.to change { Doorkeeper::AccessGrant.count }.by(-1)
    end

    it "destroys its access tokens" do
      FactoryBot.create(:access_token, application: new_application)
      FactoryBot.create(:access_token, application: new_application, revoked_at: Time.now.utc)
      expect do
        new_application.destroy
      end.to change { Doorkeeper::AccessToken.count }.by(-2)
    end
  end

  describe "#ordered_by" do
    let(:applications) { FactoryBot.create_list(:application, 5) }

    context "when a direction is not specified" do
      it "calls order with a default order of asc" do
        names = applications.map(&:name).sort
        expect(described_class.ordered_by(:name).map(&:name)).to eq(names)
      end
    end

    context "when a direction is specified" do
      it "calls order with specified direction" do
        names = applications.map(&:name).sort.reverse
        expect(described_class.ordered_by(:name, :desc).map(&:name)).to eq(names)
      end
    end
  end

  describe "#redirect_uri=" do
    context "when array of valid redirect_uris" do
      it "joins by newline" do
        new_application.redirect_uri = ["http://localhost/callback1", "http://localhost/callback2"]
        expect(new_application.redirect_uri).to eq("http://localhost/callback1\nhttp://localhost/callback2")
      end
    end

    context "when string of valid redirect_uris" do
      it "stores as-is" do
        new_application.redirect_uri = "http://localhost/callback1\nhttp://localhost/callback2"
        expect(new_application.redirect_uri).to eq("http://localhost/callback1\nhttp://localhost/callback2")
      end
    end
  end

  describe "#renew_secret" do
    let(:app) { FactoryBot.create :application }

    it "generates a new secret" do
      old_secret = app.secret
      app.renew_secret
      expect(old_secret).not_to eq(app.secret)
    end
  end

  describe "#authorized_for" do
    let(:resource_owner) { FactoryBot.create(:resource_owner) }
    let(:other_resource_owner) { FactoryBot.create(:resource_owner) }

    it "is empty if the application is not authorized for anyone" do
      expect(described_class.authorized_for(resource_owner)).to be_empty
    end

    it "returns only application for a specific resource owner" do
      FactoryBot.create(
        :access_token,
        resource_owner_id: other_resource_owner.id,
        resource_owner_type: other_resource_owner.class.name,
      )
      token = FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      )
      expect(described_class.authorized_for(resource_owner)).to eq([token.application])
    end

    it "excludes revoked tokens" do
      FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        revoked_at: 2.days.ago,
      )
      expect(described_class.authorized_for(resource_owner)).to be_empty
    end

    it "returns all applications that have been authorized" do
      token1 = FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      )
      token2 = FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
      )
      expect(described_class.authorized_for(resource_owner))
        .to eq([token1.application, token2.application])
    end

    it "returns only one application even if it has been authorized twice" do
      application = FactoryBot.create(:application)
      FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        application: application,
      )
      FactoryBot.create(
        :access_token,
        resource_owner_id: resource_owner.id,
        resource_owner_type: resource_owner.class.name,
        application: application,
      )
      expect(described_class.authorized_for(resource_owner)).to eq([application])
    end
  end

  describe "#revoke_tokens_and_grants_for" do
    it "revokes all access tokens and access grants" do
      application_id = 42
      resource_owner = double
      expect(Doorkeeper::AccessToken)
        .to receive(:revoke_all_for).with(application_id, resource_owner)
      expect(Doorkeeper::AccessGrant)
        .to receive(:revoke_all_for).with(application_id, resource_owner)

      described_class.revoke_tokens_and_grants_for(application_id, resource_owner)
    end
  end

  describe "#by_uid_and_secret" do
    context "when application is private/confidential" do
      it "finds the application via uid/secret" do
        app = FactoryBot.create :application
        authenticated = described_class.by_uid_and_secret(app.uid, app.secret)
        expect(authenticated).to eq(app)
      end

      context "when secret is wrong" do
        it "does not find the application" do
          app = FactoryBot.create :application
          authenticated = described_class.by_uid_and_secret(app.uid, "bad")
          expect(authenticated).to be_nil
        end
      end
    end

    context "when application is public/non-confidential" do
      context "when secret is blank" do
        it "finds the application" do
          app = FactoryBot.create :application, confidential: false
          authenticated = described_class.by_uid_and_secret(app.uid, nil)
          expect(authenticated).to eq(app)
        end
      end

      context "when secret is wrong" do
        it "does not find the application" do
          app = FactoryBot.create :application, confidential: false
          authenticated = described_class.by_uid_and_secret(app.uid, "bad")
          expect(authenticated).to be_nil
        end
      end
    end
  end

  describe "#confidential?" do
    let(:app) do
      FactoryBot.create(:application, confidential: confidential)
    end

    context "when application is private/confidential" do
      let(:confidential) { true }

      it { expect(app).to be_confidential }
    end

    context "when application is public/non-confidential" do
      let(:confidential) { false }

      it { expect(app).not_to be_confidential }
    end
  end

  describe "#require_pushed_authorization_requests?" do
    it "requires PAR for either the local or Client ID Metadata Document policy (RFC 9126 §6)" do
      expect(FactoryBot.create(:application)).not_to be_require_pushed_authorization_requests
      expect(FactoryBot.create(:application, require_pushed_authorization_requests: true))
        .to be_require_pushed_authorization_requests
      expect(FactoryBot.create(:application, client_id_metadata_require_pushed_authorization_requests: true))
        .to be_require_pushed_authorization_requests
      expect(
        FactoryBot.create(
          :application,
          require_pushed_authorization_requests: true,
          client_id_metadata_require_pushed_authorization_requests: false,
        ),
      ).to be_require_pushed_authorization_requests
    end

    it "is false without either column" do
      app = FactoryBot.create(
        :application,
        require_pushed_authorization_requests: true,
        client_id_metadata_require_pushed_authorization_requests: true,
      )
      allow(app).to receive(:has_attribute?).and_call_original
      allow(app).to receive(:has_attribute?).with(:require_pushed_authorization_requests).and_return(false)
      allow(app).to receive(:has_attribute?)
        .with(:client_id_metadata_require_pushed_authorization_requests).and_return(false)

      expect(app).not_to be_require_pushed_authorization_requests
    end
  end

  describe "#as_json" do
    let(:app) { FactoryBot.create :application, secret: "123123123" }

    before do
      allow(Doorkeeper.configuration)
        .to receive(:application_secret_strategy).and_return(Doorkeeper::SecretStoring::Plain)
    end

    # AR specific feature
    if DOORKEEPER_ORM == :active_record
      it "correctly works with #to_json" do
        ActiveRecord::Base.include_root_in_json = true
        expect(app.to_json(include_root_in_json: true)).to match(/application.+?:\{/)
        ActiveRecord::Base.include_root_in_json = false
      end
    end

    context "when called without authorized resource owner" do
      it "includes minimal set of attributes" do
        expect(app.as_json).to match(
          "id" => app.id,
          "name" => app.name,
          "created_at" => anything,
        )
      end

      it "includes application UID if it's public" do
        app = FactoryBot.create :application, secret: "123123123", confidential: false

        expect(app.as_json).to match(
          "id" => app.id,
          "name" => app.name,
          "created_at" => anything,
          "uid" => app.uid,
        )
      end

      it "respects custom options" do
        expect(app.as_json(except: :id)).not_to include("id")
        expect(app.as_json(only: %i[name created_at secret]))
          .to match(
            "name" => app.name,
            "created_at" => anything,
          )
      end
    end

    context "when called with authorized resource owner" do
      let(:other_owner) { FactoryBot.create(:doorkeeper_testing_user) }

      # Build the model after enabling the owner feature so `belongs_to :owner`
      # is declared (the gate is evaluated at include time, see #1831).
      let(:owner_application_class) { build_application_model }
      let(:app) do
        owner_application_class.new(FactoryBot.attributes_for(:application)).tap do |application|
          application.secret = "123123123"
          application.owner = owner
          application.save!
        end
      end

      before do
        Doorkeeper.configure do
          orm DOORKEEPER_ORM
          enable_application_owner confirmation: false
        end
      end

      it "includes all the attributes" do
        expect(app.as_json(current_resource_owner: owner))
          .to include(
            "secret" => "123123123",
            "redirect_uri" => app.redirect_uri,
            "uid" => app.uid,
          )
      end

      it "doesn't include unsafe attributes if current owner isn't the same as owner" do
        expect(app.as_json(current_resource_owner: other_owner))
          .not_to include("redirect_uri")
      end
    end

    # Regression test for #1831: when `enable_application_owner` is off,
    # `belongs_to :owner` is NOT declared, so a schema without the
    # `owner_id` / `owner_type` columns no longer exposes a misleading
    # `:owner` association. The `respond_to?(:owner) && owner && ...` guard
    # in `#as_json` must still short-circuit safely in that shape (no owner
    # columns, `enable_application_owner` off): `respond_to?(:owner)` is
    # false, the public attribute branch runs, and nothing raises.
    if DOORKEEPER_ORM == :active_record
      context "when the schema lacks owner columns" do
        before(:all) do
          ActiveRecord::Base.connection.create_table(:oauth_applications_no_owner) do |t|
            t.string :name, null: false
            t.string :uid, null: false
            t.string :secret
            t.text :redirect_uri
            t.string :scopes, default: "", null: false
            t.boolean :confidential, default: true, null: false
            t.timestamps
          end
        end

        after(:all) do
          ActiveRecord::Base.connection.drop_table(:oauth_applications_no_owner)
        end

        let(:no_owner_class) do
          Class.new(::ActiveRecord::Base) do
            include Doorkeeper::Orm::ActiveRecord::Mixins::Application
            self.table_name = "oauth_applications_no_owner"
          end
        end

        let(:no_owner_app) do
          no_owner_class.create!(name: "NoOwnerApp", redirect_uri: "https://example.com")
        end

        it "leaves the owner columns out of the schema" do
          expect(no_owner_class.column_names).not_to include("owner_id", "owner_type")
        end

        it "does not declare belongs_to :owner when the feature is off" do
          expect(Doorkeeper.config.enable_application_owner?).to be(false)
          expect(no_owner_class.reflect_on_association(:owner)).to be_nil
          expect(no_owner_app).not_to respond_to(:owner)
        end

        it "renders the public attribute set without raising" do
          expect(Doorkeeper.config.enable_application_owner?).to be(false)
          expect { no_owner_app.as_json }.not_to raise_error
          expect(no_owner_app.as_json).to match(
            "id" => no_owner_app.id,
            "name" => "NoOwnerApp",
            "created_at" => anything,
          )
        end

        it "ignores :current_resource_owner without raising" do
          expect { no_owner_app.as_json(current_resource_owner: owner) }.not_to raise_error
          expect(no_owner_app.as_json(current_resource_owner: owner))
            .not_to include("redirect_uri", "secret")
        end
      end
    end
  end

  if DOORKEEPER_ORM == :active_record
    context "when custom model class configured", active_record: true do
      # `CustomApp` is rebuilt inside each context's `before`, after the
      # owner feature is configured, so its include-time owner gate (#1831)
      # reflects that context's `enable_application_owner` setting.
      let(:new_application) { CustomApp.new(FactoryBot.attributes_for(:application)) }

      context "without confirmation" do
        before do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            application_class "CustomApp"
            enable_application_owner confirmation: false
          end

          stub_const("CustomApp", build_application_model)
        end

        it "is valid given valid attributes" do
          expect(new_application).to be_valid
        end
      end

      context "with confirmation" do
        before do
          Doorkeeper.configure do
            orm DOORKEEPER_ORM
            application_class "CustomApp"
            enable_application_owner confirmation: true
          end

          stub_const("CustomApp", build_application_model)
        end

        it "is invalid without owner" do
          expect(new_application).not_to be_valid
          new_application.owner = owner
          expect(new_application).to be_valid
        end
      end
    end
  end
end
