require 'rack'

module CCInitializers
  def self.forwarded_priority(_cc_config)
    # Prefer the ingress-appended XFF chain over client-supplied Forwarded.
    Rack::Request.forwarded_priority = %i[x_forwarded forwarded]
  end
end
