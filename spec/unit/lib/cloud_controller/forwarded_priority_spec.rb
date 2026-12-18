require 'spec_helper'

RSpec.describe CCInitializers do
  around do |example|
    previous_priority = Rack::Request.forwarded_priority
    example.run
  ensure
    Rack::Request.forwarded_priority = previous_priority
  end

  describe '.forwarded_priority' do
    it 'prefers XFF to Forwarded' do
      Rack::Request.forwarded_priority = %i[forwarded x_forwarded]
      described_class.forwarded_priority({})

      expect(Rack::Request.forwarded_priority).to eq(%i[x_forwarded forwarded])
    end

    it 'uses the last untrusted XFF address rather than a spoofed first element or Forwarded' do
      described_class.forwarded_priority({})
      request = ActionDispatch::Request.new(
        'REMOTE_ADDR' => '127.0.0.1',
        'HTTP_FORWARDED' => 'for=198.51.100.7',
        'HTTP_X_FORWARDED_FOR' => '198.51.100.8, 52.19.156.210, 10.0.72.0'
      )

      expect(request.ip).to eq('52.19.156.210')
    end

    it 'also applies the global priority to Rack forwarded host, scheme and port' do
      described_class.forwarded_priority({})
      request = Rack::Request.new(
        'REMOTE_ADDR' => '127.0.0.1',
        'HTTP_FORWARDED' => 'for=198.51.100.7;host=forwarded.example;proto=http',
        'HTTP_X_FORWARDED_HOST' => 'api.example',
        'HTTP_X_FORWARDED_PROTO' => 'https',
        'HTTP_X_FORWARDED_PORT' => '8443'
      )

      expect([request.host, request.scheme, request.port]).to eq(['api.example', 'https', 8443])
    end
  end
end
