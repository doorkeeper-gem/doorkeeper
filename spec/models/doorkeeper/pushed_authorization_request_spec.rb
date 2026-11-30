# frozen_string_literal: true

require "spec_helper"

RSpec.describe Doorkeeper::PushedAuthorizationRequest do
  let(:application) { FactoryBot.create(:application) }
  let(:pushed) { described_class.push!(application, { "response_type" => "code" }, 60) }

  context "with enable_multiple_database_roles" do
    before { config_is_set(:enable_multiple_database_roles, true) }

    # A replica serving the user-agent's GET may lag behind the client's
    # backchannel push, and refuses the delete.
    it "pushes, looks up and uses up the request on the primary" do
      expect(ActiveRecord::Base).to receive(:connected_to).with(role: :writing).exactly(3).times.and_call_original

      loaded = described_class.find_valid(pushed.request_uri, application.uid)

      expect(loaded.consume!).to be(true)
    end

    # The application row too may be one a metadata-document client's push just wrote.
    it "looks the client up on the primary as well" do
      on_primary = false
      allow(ActiveRecord::Base).to receive(:connected_to).with(role: :writing) do |**, &block|
        on_primary = true
        block.call.tap { on_primary = false }
      end
      request_uri = pushed.request_uri
      expect(Doorkeeper::OAuth::Client).to receive(:find).and_wrap_original do |find, *args|
        expect(on_primary).to be(true)
        find.call(*args)
      end

      expect(described_class.find_valid(request_uri, application.uid)).to eq(pushed)
    end
  end

  describe "#consume!" do
    it "uses the request up once (RFC 9126 §4)" do
      expect(pushed.consume!).to be(true)
      expect(pushed.consume!).to be(false)
      expect(described_class.exists?(pushed.id)).to be(false)
    end

    it "refuses a request that expired after it was loaded (RFC 9126 §4)" do
      loaded = described_class.find_valid(pushed.request_uri, application.uid)

      Timecop.travel(61.seconds.from_now) do
        expect(loaded.consume!).to be(false)
      end
    end
  end
end
