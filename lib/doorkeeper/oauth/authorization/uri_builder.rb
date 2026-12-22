# frozen_string_literal: true

require "rack/utils"

module Doorkeeper
  module OAuth
    module Authorization
      class URIBuilder
        class << self
          def uri_with_query(url, parameters = {})
            uri = URI.parse(url)
            original_query = Rack::Utils.parse_query(uri.query)
            # RFC 6749 §3.1.2 requires retaining the registered query, including
            # empty values. Filter only the response and match Rack's string keys
            # so a supplied response parameter replaces a same-named entry once.
            response = response_parameters(parameters.transform_keys(&:to_s))
            uri.query = Rack::Utils.build_query(original_query.merge(response))
            uri.to_s
          end

          def uri_with_fragment(url, parameters = {})
            uri = URI.parse(url)
            uri.fragment = Rack::Utils.build_query(response_parameters(parameters))
            uri.to_s
          end

          private

          def response_parameters(parameters)
            parameters.reject { |key, value| omit_parameter?(key, value) }
          end

          # RFC 6749 Appendix A.5 allows spaces in state, even as the entire value.
          def omit_parameter?(key, value)
            return value.empty? if key.to_s == "state" && value.is_a?(String)

            value.blank?
          end
        end
      end
    end
  end
end
