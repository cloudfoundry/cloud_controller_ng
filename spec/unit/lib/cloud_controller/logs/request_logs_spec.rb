require 'spec_helper'
require 'cloud_controller/logs/request_logs'

module VCAP::CloudController::Logs
  RSpec.describe RequestLogs do
    let(:request_logs) { RequestLogs.new(logger) }
    let(:logger) { double('logger', info: nil, error: nil) }
    let(:fake_ip) { 'ip' }
    let(:fake_fullpath) { 'fullpath' }
    let(:fake_request) { double('request', request_method: 'request_method', ip: fake_ip, filtered_path: 'filtered_path', fullpath: fake_fullpath) }
    let(:request_id) { 'ID' }
    let(:time_taken_ms) { 30 }
    let(:total_db_query_time_us) { 123_456 }
    let(:db_query_count) { 5 }
    let(:env) { { 'cf.user_guid' => 'user-guid', 'REMOTE_ADDR' => fake_ip } }
    let(:status) { 200 }

    let(:additional_fields) do
      { request_method: 'request_method',
        request_fullpath: 'filtered_path' }
    end

    describe 'trusted client IP attribution' do
      let(:env) do
        Rack::MockRequest.env_for('/v3/apps').merge(
          'cf.request_id' => request_id,
          'REMOTE_ADDR' => '10.0.0.1',
          'HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42',
          'HTTP_FORWARDED' => 'for=198.51.100.7',
          'HTTP_X_FORWARDED_FOR' => '198.51.100.8, 203.0.113.43, 10.0.0.2'
        )
      end

      before { TestConfig.override(trusted_client_ip_header: 'X-Cf-True-Client-Ip') }

      shared_examples 'logs the resolved IP' do
        it 'uses the same resolved IP in Started and Incomplete lines' do
          request_logs.start_request(request_id, env)
          request_logs.log_incomplete_requests

          expect(logger).to have_received(:info).with(/Started.*ip: #{Regexp.escape(expected_ip)} with/, anything)
          expect(logger).to have_received(:error).with(/Incomplete.*ip: #{Regexp.escape(expected_ip)} with/, anything)
        end
      end

      context 'with a trusted header and spoofed forwarding headers' do
        let(:expected_ip) { '203.0.113.42' }

        it_behaves_like 'logs the resolved IP'
      end

      context 'without the trusted header' do
        let(:expected_ip) { '203.0.113.43' }

        before { env.delete('HTTP_X_CF_TRUE_CLIENT_IP') }

        it_behaves_like 'logs the resolved IP'
      end

      context 'before configuration has been loaded' do
        let(:expected_ip) { '203.0.113.43' }

        before { allow(VCAP::CloudController::Config).to receive(:config).and_return(nil) }

        it_behaves_like 'logs the resolved IP'
      end

      context 'with the reported XFF chain and anonymization enabled' do
        let(:expected_ip) { '52.19.156.0' }

        before do
          TestConfig.override(logging: { anonymize_ips: true })
          env['HTTP_X_FORWARDED_FOR'] = '198.51.100.8, 52.19.156.210, 10.0.72.0'
        end

        it_behaves_like 'logs the resolved IP'
      end

      context 'with anonymization enabled' do
        let(:expected_ip) { '203.0.113.0' }

        before { TestConfig.override(trusted_client_ip_header: 'X-Cf-True-Client-Ip', logging: { anonymize_ips: true }) }

        it_behaves_like 'logs the resolved IP'
      end

      it 'attributes an unauthenticated 401 response to the trusted IP' do
        app = ->(_) { [401, {}, []] }
        middleware = CloudFoundry::Middleware::RequestLogs.new(app, request_logs)

        expect(middleware.call(env).first).to eq(401)
        expect(logger).to have_received(:info).with(/Started.*user: , ip: 203\.0\.113\.42 with/, anything)
        expect(logger).to have_received(:info).with('Completed 401 vcap-request-id: ID', anything)
      end
    end

    describe 'logging' do
      before do
        allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
      end

      describe '#start_request' do
        it 'logs the start of the request' do
          request_logs.start_request(request_id, env)
          expect(logger).to have_received(:info).with(/Started.+user: user-guid.+with vcap-request-id: ID/, additional_fields)
        end

        context 'request to /healthz endpoint' do
          let(:fake_fullpath) { '/healthz' }

          it 'does not log the start of the request' do
            request_logs.start_request(request_id, env)
            expect(logger).not_to have_received(:info)
          end
        end
      end

      describe '#complete_request' do
        context 'with a matching start request' do
          before do
            request_logs.instance_variable_set(:@incomplete_requests, { request_id => {} })
          end

          it 'logs the completion of the request' do
            request_logs.complete_request(request_id, status, env, time_taken_ms, total_db_query_time_us, db_query_count)
            expect(logger).to have_received(:info).with(
              /\ACompleted 200 vcap-request-id: ID/,
              time_taken_in_ms: 30,
              total_db_query_time_in_ms: 123.456,
              db_query_count: 5,
              request_method: 'request_method',
              request_fullpath: 'filtered_path',
              status_code: 200
            )
          end
        end

        context 'without a matching start request' do
          it 'does not log the completion of the request' do
            request_logs.complete_request(request_id, status, env, time_taken_ms, total_db_query_time_us, db_query_count)
            expect(logger).not_to have_received(:info)
          end
        end
      end

      describe '#incomplete_request' do
        it 'logs the incomplete request' do
          request_logs.start_request(request_id, env)
          request_logs.log_incomplete_requests
          expect(logger).to have_received(:error).with(/Incomplete request.+user: user-guid.+with vcap-request-id: ID/, additional_fields)
        end
      end

      context 'anonymize_ips flag is true' do
        before do
          TestConfig.override(logging: { anonymize_ips: 'true' })
        end

        it 'logs unknown when no valid IP is available' do
          request_logs.start_request(request_id, env)
          expect(logger).to have_received(:info).with(/ip: unknown/, additional_fields)
        end
      end

      context 'request with ipv4 address' do
        let(:fake_ip) { '192.168.1.80' }

        context 'anonymize_ips flag is false' do
          it 'logs full ipv4 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 192.168.1.80/, additional_fields)
          end
        end

        context 'anonymize_ips flag is true' do
          before do
            TestConfig.override(logging: { anonymize_ips: 'true' })
          end

          it 'logs anonymized ipv4 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 192.168.1.0/, additional_fields)
          end
        end
      end

      context 'request with ipv6 address' do
        let(:fake_ip) { '2001:0db8:85a3:1234:0000:8a2e:0370:7334' }

        context 'anonymize_ips flag is false' do
          it 'logs canonical and unaltered ipv6 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 2001:0db8:85a3:1234:0000:8a2e:0370:7334/, additional_fields)
          end
        end

        context 'anonymize_ips flag is true' do
          before do
            TestConfig.override(logging: { anonymize_ips: 'true' })
          end

          it 'logs canonical and anonymized ipv6 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 2001:0db8:85a3:0000:0000:0000:0000:0000/, additional_fields)
          end
        end
      end

      context 'request with non canonical(shortened) ipv6 address' do
        let(:fake_ip) { '2001:db8:85a3:1234::370:0' }

        context 'anonymize_ips flag is false' do
          it 'logs canonical and unaltered ipv6 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 2001:0db8:85a3:1234:0000:0000:0370:0000/, additional_fields)
          end
        end

        context 'anonymize_ips flag is true' do
          before do
            TestConfig.override(logging: { anonymize_ips: 'true' })
          end

          it 'logs canonical and anonymized ipv6 addresses' do
            request_logs.start_request(request_id, env)
            expect(logger).to have_received(:info).with(/ip: 2001:0db8:85a3:0000:0000:0000:0000:0000/, additional_fields)
          end
        end
      end
    end
  end
end
