require 'spec_helper'
require 'mixins/user_id'

module CloudFoundry
  module Middleware
    RSpec.describe 'UserId mixin' do
      let(:implementor) do
        Class.new { include CloudFoundry::Middleware::UserId }.new
      end

      describe '#get_user_id' do
        context 'when cf.user_guid is present' do
          it 'returns the user guid' do
            env = { 'cf.user_guid' => 'some-user-guid', 'PATH_INFO' => '/v3/apps', 'HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42' }
            expect(implementor.get_user_id(env)).to eq('some-user-guid')
          end
        end

        context 'when cf.user_guid is absent' do
          let(:env) do
            { 'PATH_INFO' => '/v3/apps', 'REMOTE_ADDR' => '10.0.0.1',
              'HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42', 'HTTP_X_FORWARDED_FOR' => '198.51.100.7, 203.0.113.43, 10.0.0.2',
              'HTTP_FORWARDED' => 'for=198.51.100.8' }
          end

          before { TestConfig.override(trusted_client_ip_header: 'X-Cf-True-Client-Ip') }

          it 'returns the trusted client IP' do
            expect(implementor.get_user_id(env)).to eq('203.0.113.42')
          end

          it 'falls back to Rack IP resolution rather than first-XFF' do
            env.delete('HTTP_X_CF_TRUE_CLIENT_IP')

            expect(implementor.get_user_id(env)).to eq('203.0.113.43')
          end
        end
      end

      describe '#user_token?' do
        it 'returns true when cf.user_guid is set' do
          env = { 'cf.user_guid' => 'some-user-guid' }
          expect(implementor).to be_user_token(env)
        end

        it 'returns false when cf.user_guid is absent' do
          expect(implementor).not_to be_user_token({})
        end

        it 'returns false when cf.user_guid is nil' do
          expect(implementor).not_to be_user_token({ 'cf.user_guid' => nil })
        end
      end
    end
  end
end
