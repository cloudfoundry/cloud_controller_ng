require 'ipaddr'

module CloudFoundry
  module Middleware
    module ClientIp
      # Only trust headers overwritten by an ingress that clients cannot bypass.
      def client_ip(request)
        header = VCAP::CloudController::Config.config&.get(:trusted_client_ip_header)
        if header.present?
          header = header.upcase
          key = header.tr('-', '_')
          # Only Content-Type/Length use dedicated Rack keys; other names must stay in the HTTP namespace.
          key = "HTTP_#{key}" unless %w[CONTENT-TYPE CONTENT-LENGTH].include?(header)
          ip = request.get_header(key)
        end

        # shortcut: Rack fallback is spoofable with uncontrolled proxies; configure an authoritative header for protection.
        parse_client_ip(ip) || parse_client_ip(request.ip) || 'unknown'
      end

      private

      def parse_client_ip(value)
        # Accept literals only; IPAddr also accepts CIDRs and bracketed/scoped IPv6.
        return unless value&.match?(/\A[0-9a-fA-F:.]+\z/)

        IPAddr.new(value).to_s
      rescue IPAddr::InvalidAddressError
        nil
      end
    end
  end
end
