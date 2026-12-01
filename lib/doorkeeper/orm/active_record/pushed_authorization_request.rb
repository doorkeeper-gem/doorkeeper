# frozen_string_literal: true

require "doorkeeper/orm/active_record/mixins/pushed_authorization_request"

module Doorkeeper
  class PushedAuthorizationRequest < ::ActiveRecord::Base
    include Doorkeeper::Orm::ActiveRecord::Mixins::PushedAuthorizationRequest
  end
end
