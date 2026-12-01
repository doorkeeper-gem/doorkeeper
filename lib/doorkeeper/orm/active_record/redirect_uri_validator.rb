# frozen_string_literal: true

require "uri"

module Doorkeeper
  # ActiveModel validator for redirect URI validation in according
  # to OAuth standards and Doorkeeper configuration.
  class RedirectUriValidator < ActiveModel::EachValidator
    def validate_each(record, attribute, value)
      if value.blank?
        return if Doorkeeper.config.allow_blank_redirect_uri?(record)

        record.errors.add(attribute, :blank)
      else
        value.split.each do |val|
          next if handled_as_oob_redirect_uri?(record, attribute, val)

          uri = ::URI.parse(val)
          record.errors.add(attribute, :forbidden_uri) if forbidden_uri?(uri)
          record.errors.add(attribute, :fragment_present) unless uri.fragment.nil?
          record.errors.add(attribute, :unspecified_scheme) if unspecified_scheme?(uri)
          record.errors.add(attribute, :relative_uri) if relative_uri?(uri)
          record.errors.add(attribute, :secured_uri) if invalid_ssl_uri?(uri)
          record.errors.add(attribute, :invalid_uri) if unspecified_host?(uri)
        end
      end
    rescue URI::InvalidURIError
      record.errors.add(attribute, :invalid_uri)
    end

    private

    # An out-of-band URI is no URI to parse; it is accepted only with allow_oob_redirect_uris.
    def handled_as_oob_redirect_uri?(record, attribute, uri)
      return false unless Doorkeeper::OAuth::NonStandard::IETF_WG_OAUTH2_OOB_METHODS.include?(uri)

      record.errors.add(attribute, :forbidden_uri) unless Doorkeeper.config.allow_oob_redirect_uris
      true
    end

    # Script schemes are refused before the host application's rule is
    # consulted, so a `forbid_redirect_uri` that rejects them too does not
    # report the error twice.
    def forbidden_uri?(uri)
      Doorkeeper::OAuth::Helpers::URIChecker.script_scheme?(uri) ||
        Doorkeeper.config.forbid_redirect_uri.call(uri)
    end

    def unspecified_scheme?(uri)
      return true if uri.opaque.present?

      %w[localhost].include?(uri.try(:scheme))
    end

    def unspecified_host?(uri)
      uri.is_a?(URI::HTTP) && uri.host.blank?
    end

    # A redirect URI must be absolute, i.e. carry a scheme. A URI without one
    # is a relative reference (RFC 3986 Section 4.2) and is rejected. This
    # includes a network-path reference such as "//example.com", which parses
    # with no scheme but a host: a user agent resolves it against the current
    # scheme, so it must not be accepted as a redirect URI.
    def relative_uri?(uri)
      uri.scheme.nil?
    end

    def invalid_ssl_uri?(uri)
      return false if allowed_http_loopback_uri?(uri)

      forces_ssl = Doorkeeper.config.force_ssl_in_redirect_uri
      non_https = uri.try(:scheme) == "http"

      if forces_ssl.respond_to?(:call)
        forces_ssl.call(uri) && non_https
      else
        forces_ssl && non_https
      end
    end

    # RFC 8252 Section 7.3 lets native apps receive the redirect on a
    # loopback interface over plain http, as it never leaves the device.
    # With allow_http_loopback_redirect_uris such a URI passes before
    # force_ssl_in_redirect_uri is consulted, be it a boolean or a callable.
    # @see https://datatracker.ietf.org/doc/html/rfc8252#section-7.3
    def allowed_http_loopback_uri?(uri)
      Doorkeeper.config.allow_http_loopback_redirect_uris &&
        Doorkeeper::OAuth::Helpers::URIChecker.loopback_uri?(uri)
    end
  end
end
