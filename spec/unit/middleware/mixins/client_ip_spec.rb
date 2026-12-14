require 'spec_helper'
require 'mixins/client_ip'
require 'stringio'

module CloudFoundry
  module Middleware
    RSpec.describe 'ClientIp mixin' do
      let(:implementor) do
        Class.new { include CloudFoundry::Middleware::ClientIp }.new
      end

      let(:env) do
        {
          'REMOTE_ADDR' => '10.0.0.1',
          'HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42',
          'HTTP_FORWARDED' => 'for=198.51.100.7',
          'HTTP_X_FORWARDED_FOR' => '198.51.100.8, 203.0.113.43, 10.0.0.2'
        }
      end
      let(:request) { ActionDispatch::Request.new(env) }

      before { TestConfig.override(trusted_client_ip_header: 'X-Cf-True-Client-Ip') }

      it 'uses the configured header, ignoring both forwarding headers' do
        expect(request).not_to receive(:ip)
        expect(implementor.client_ip(request)).to eq('203.0.113.42')
      end

      it 'does not call an unrelated parse_ip method on the host' do
        implementor.define_singleton_method(:parse_ip) { |_value| raise 'host parser must not be used' }

        expect(implementor.client_ip(request)).to eq('203.0.113.42')
        env.delete('HTTP_X_CF_TRUE_CLIENT_IP')
        expect(implementor.client_ip(request)).to eq('203.0.113.43')
      end

      it 'uses Rack IP resolution when configuration has not been loaded' do
        allow(VCAP::CloudController::Config).to receive(:config).and_return(nil)

        expect(implementor.client_ip(request)).to eq('203.0.113.43')
      end

      [nil, '', '   '].each do |peer|
        it "uses an unknown identity when the transport peer is #{peer.inspect}" do
          env.delete('HTTP_X_CF_TRUE_CLIENT_IP')
          env.delete('HTTP_X_FORWARDED_FOR')
          env.delete('HTTP_FORWARDED')
          env['REMOTE_ADDR'] = peer

          expect(implementor.client_ip(request)).to eq('unknown')
        end
      end

      it 'supports a different header name, case-insensitively' do
        TestConfig.override(trusted_client_ip_header: 'x-edge-client-ip')
        env['HTTP_X_EDGE_CLIENT_IP'] = '203.0.113.43'

        expect(implementor.client_ip(request)).to eq('203.0.113.43')
      end

      {
        'x_client_ip' => 'HTTP_X_CLIENT_IP',
        'x.client-ip' => 'HTTP_X.CLIENT_IP',
        'Remote-Addr' => 'HTTP_REMOTE_ADDR',
        'rack.input' => 'HTTP_RACK.INPUT',
        'HTTP_X_CF_TRUE_CLIENT_IP' => 'HTTP_HTTP_X_CF_TRUE_CLIENT_IP',
        'Content-Type' => 'CONTENT_TYPE'
      }.each do |header_name, header_key|
        it "reads #{header_name} as an HTTP header, not an internal environment key" do
          TestConfig.override(trusted_client_ip_header: header_name)
          env[header_key] = '203.0.113.44'
          env['rack.input'] = StringIO.new('request body')

          expect(implementor.client_ip(request)).to eq('203.0.113.44')
        end
      end

      it 'does not read the request body when an environment-looking header is absent' do
        TestConfig.override(trusted_client_ip_header: 'rack.input')
        env['rack.input'] = StringIO.new('request body')

        expect(implementor.client_ip(request)).to eq('203.0.113.43')
      end

      it 'canonicalizes IPv6 addresses for a stable rate-limit key' do
        env['HTTP_X_CF_TRUE_CLIENT_IP'] = '2001:0db8:0000:0000:0000:0000:0000:0001'

        expect(implementor.client_ip(request)).to eq('2001:db8::1')
      end

      [nil, '', '   ', 'not-an-ip', '999.1.2.3', '203.0.113.42, 203.0.113.43',
       '203.0.113.42/24', '[2001:db8::1]', 'fe80::1%eth0', "203.0.113.42\nsrc=198.51.100.7"].each do |value|
        it "uses Rack IP resolution when the configured header is #{value.inspect}" do
          env['HTTP_X_CF_TRUE_CLIENT_IP'] = value

          expect(implementor.client_ip(request)).to eq('203.0.113.43')
        end
      end

      [nil, '', '   '].each do |header|
        it "uses Rack IP resolution when the configuration is #{header.inspect}" do
          TestConfig.override(trusted_client_ip_header: header)

          expect(implementor.client_ip(request)).to eq('203.0.113.43')
        end
      end

      it 'uses unknown when Rack returns a malformed address' do
        env.delete('HTTP_X_CF_TRUE_CLIENT_IP')
        allow(request).to receive(:ip).and_return('not-an-ip src=198.51.100.7')

        expect(implementor.client_ip(request)).to eq('unknown')
      end

      it 'uses the transport peer when no forwarding metadata exists' do
        env.delete('HTTP_X_CF_TRUE_CLIENT_IP')
        env.delete('HTTP_X_FORWARDED_FOR')
        env.delete('HTTP_FORWARDED')

        expect(implementor.client_ip(request)).to eq('10.0.0.1')
      end
    end
  end
end
