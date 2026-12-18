require 'spec_helper'

module CloudFoundry
  module Middleware
    RSpec.describe RateLimiter do
      let(:middleware) do
        RateLimiter.new(
          app,
          {
            logger:,
            per_process_general_limit:,
            global_general_limit:,
            per_process_unauthenticated_limit:,
            global_unauthenticated_limit:,
            per_process_admin_limit:,
            global_admin_limit:,
            interval:
          }
        )
      end
      let(:expiring_request_counter) { instance_double(ExpiringRequestCounter) }

      let(:app) { double(:app, call: [200, {}, 'a body']) }
      let(:per_process_general_limit) { 100 }
      let(:global_general_limit) { 1000 }
      let(:per_process_unauthenticated_limit) { 10 }
      let(:global_unauthenticated_limit) { 100 }
      let(:per_process_admin_limit) { -1 }
      let(:global_admin_limit) { -1 }
      let(:interval) { 60 }
      let(:logger) { double('logger') }
      let(:expires_in) { 10.minutes.to_i }

      let(:unauthenticated_env) { { some: 'env' } }
      let(:user_1_guid) { 'user-id-1' }
      let(:user_1_env) { { 'cf.user_guid' => user_1_guid } }

      let(:frozen_time) { Time.utc(2015, 10, 21, 7, 28) + Time.zone_offset('PDT') }
      let(:frozen_epoch) { frozen_time.to_i }

      before do
        TestConfig.override(trusted_client_ip_header: 'X-Cf-True-Client-Ip')
        middleware.instance_variable_set('@expiring_request_counter', expiring_request_counter)
        allow(expiring_request_counter).to receive(:increment).and_return([1, expires_in])
        Timecop.freeze frozen_time
      end

      after do
        Timecop.return
      end

      describe 'headers' do
        describe 'X-RateLimit-Limit' do
          it 'shows the user the total request limit' do
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Limit']).to eq(global_general_limit.to_s)
          end
        end

        describe 'X-RateLimit-Remaining' do
          let(:user_2_guid) { 'user-id-2' }
          let(:user_2_env) { { 'cf.user_guid' => user_2_guid } }

          it 'shows the user the number of remaining requests rounded down to nearest 10%' do
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('900')

            allow(expiring_request_counter).to receive(:increment).and_return([11, expires_in])
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('800')
          end

          it "tracks user's remaining requests independently" do
            expect(expiring_request_counter).to receive(:increment).with(user_1_guid, interval, logger).and_return([1, expires_in])
            expect(expiring_request_counter).to receive(:increment).with(user_2_guid, interval, logger).and_return([11, expires_in])

            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('900')

            _, response_headers, = middleware.call(user_2_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('800')
          end
        end

        describe 'X-RateLimit-Reset' do
          it 'shows the user when the interval will expire' do
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Reset']).to eq((frozen_epoch + expires_in).to_s)
          end
        end

        describe 'X-RateLimit-Reason' do
          it 'contains the reason for rate limiting' do
            allow(expiring_request_counter).to receive(:increment).and_return([per_process_general_limit + 1, expires_in])
            _, response_headers, = middleware.call(user_1_env.merge('PATH_INFO' => '/v3/foo'))
            expect(response_headers['X-RateLimit-Reason']).to eq('RateLimiter')
          end
        end
      end

      it 'increments the counter and allows the request to continue' do
        middleware.call(user_1_env)
        expect(expiring_request_counter).to have_received(:increment).with(user_1_guid, interval, logger)
        expect(app).to have_received(:call)
      end

      it 'does not drop headers created in next middleware' do
        allow(app).to receive(:call).and_return([200, { 'from' => 'wrapped-app' }, 'a body'])
        _, headers, = middleware.call(user_1_env)
        expect(headers).to match(hash_including('from' => 'wrapped-app'))
      end

      describe 'when the user is not logged in' do
        let(:expires_in_2) { expires_in + 5.minutes.to_i }

        describe 'when the user has basic auth credentials' do
          let(:basic_auth_env) { { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials('user', 'pass') } }

          it_behaves_like 'exempted from rate limiting' do
            let(:env) { basic_auth_env }
          end
        end

        describe 'exempting internal endpoints' do
          context 'when the user is hitting a path starting with "/internal"' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/internal/pants/1234') }

            it_behaves_like 'exempted from rate limiting' do
              let(:env) { unauthenticated_env }
            end
          end

          context 'when the user is hitting a path containing, but NOT starting with "/internal"' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/pants/internal/1234', get_header: '203.0.113.42') }

            it 'rate limits them' do
              allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
              expect(expiring_request_counter).to receive(:increment).with('203.0.113.42', interval, logger).and_return([0, expires_in])
              _, response_headers, = middleware.call(unauthenticated_env)
              expect(response_headers['X-RateLimit-Limit']).not_to be_nil
              expect(response_headers['X-RateLimit-Remaining']).not_to be_nil
              expect(response_headers['X-RateLimit-Reset']).not_to be_nil
            end
          end
        end

        describe 'exempting root endpoints' do
          context 'when the user is hitting the / path' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/') }

            it_behaves_like 'exempted from rate limiting' do
              let(:env) { unauthenticated_env }
            end
          end

          context 'when the user is hitting the /v2/info path' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/v2/info') }

            it_behaves_like 'exempted from rate limiting' do
              let(:env) { unauthenticated_env }
            end
          end

          context 'when the user is hitting the /v3 path' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/v3') }

            it_behaves_like 'exempted from rate limiting' do
              let(:env) { unauthenticated_env }
            end
          end

          context 'when the user is hitting the /healthz path' do
            let(:fake_request) { instance_double(ActionDispatch::Request, fullpath: '/healthz') }

            it_behaves_like 'exempted from rate limiting' do
              let(:env) { unauthenticated_env }
            end
          end
        end

        describe 'when the user has the configured trusted IP header' do
          let(:forwarded_ip) { '203.0.113.42' }
          let(:forwarded_ip_2) { '203.0.113.43' }
          let(:fake_request) { instance_double(ActionDispatch::Request, get_header: forwarded_ip, ip: 'proxy-ip', fullpath: '/some/path') }
          let(:fake_request_2) { instance_double(ActionDispatch::Request, get_header: forwarded_ip_2, ip: 'proxy-ip', fullpath: '/some/path') }

          it 'uses unauthenticated_limit instead of general_limit' do
            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Limit']).to eq(global_unauthenticated_limit.to_s)
          end

          it 'identifies them by the trusted IP header' do
            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
            expect(expiring_request_counter).to receive(:increment).with(forwarded_ip, interval, logger).and_return([1, expires_in])
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('90')
            expect(response_headers['X-RateLimit-Reset']).to eq((frozen_epoch + expires_in).to_s)

            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request_2)
            expect(expiring_request_counter).to receive(:increment).with(forwarded_ip_2, interval, logger).and_return([3, expires_in_2])
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('70')
            expect(response_headers['X-RateLimit-Reset']).to eq((frozen_epoch + expires_in_2).to_s)
          end
        end

        describe 'when there is no trusted IP header' do
          let(:ip) { '203.0.113.43' }
          let(:ip_2) { '203.0.113.44' }
          let(:fake_request) { instance_double(ActionDispatch::Request, get_header: nil, ip: ip, fullpath: '/some/path') }
          let(:fake_request_2) { instance_double(ActionDispatch::Request, get_header: nil, ip: ip_2, fullpath: '/some/path') }

          it 'uses unauthenticated_limit instead of general_limit' do
            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Limit']).to eq(global_unauthenticated_limit.to_s)
          end

          it 'identifies them by the Rack-resolved client IP' do
            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request)
            expect(expiring_request_counter).to receive(:increment).with(ip, interval, logger).and_return([1, expires_in])
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('90')
            expect(response_headers['X-RateLimit-Reset']).to eq((frozen_epoch + expires_in).to_s)

            allow(ActionDispatch::Request).to receive(:new).and_return(fake_request_2)
            expect(expiring_request_counter).to receive(:increment).with(ip_2, interval, logger).and_return([3, expires_in_2])
            _, response_headers, = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('70')
            expect(response_headers['X-RateLimit-Reset']).to eq((frozen_epoch + expires_in_2).to_s)
          end
        end
      end

      describe 'rotating spoofed forwarding headers' do
        let(:expiring_request_counter) { ExpiringRequestCounter.new('trusted-ip-regression') }
        let(:app) { double(:app, call: [401, {}, []]) }
        let(:per_process_unauthenticated_limit) { 250 }
        let(:global_unauthenticated_limit) { 250 }
        let(:interval) { 1 }
        let(:client_headers) { { 'HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42' } }
        let(:remote_addr) { '10.0.0.1' }
        let(:forwarded_client_ip) { '203.0.113.43' }

        before { allow(expiring_request_counter).to receive(:increment).and_call_original }

        shared_examples 'enforces the unauthenticated limit' do
          it 'rejects request 251 despite rotating both forwarding headers' do
            statuses = 251.times.map do |index|
              env = Rack::MockRequest.env_for('/v3/apps').merge(client_headers).merge(
                'REMOTE_ADDR' => remote_addr
              )
              if forwarded_client_ip
                env['HTTP_X_FORWARDED_FOR'] = "198.51.100.#{index}, #{forwarded_client_ip}, 10.0.0.2"
                env['HTTP_FORWARDED'] = "for=192.0.2.#{index}"
              end
              middleware.call(env).first
            end

            expect(statuses.first(250)).to all(eq(401))
            expect(statuses.last).to eq(429)
          end
        end

        context 'with a constant trusted IP' do
          it_behaves_like 'enforces the unauthenticated limit'
        end

        context 'without a trusted IP' do
          let(:client_headers) { {} }

          it_behaves_like 'enforces the unauthenticated limit'

          it 'keeps different XFF clients behind the same proxy in separate buckets' do
            env = Rack::MockRequest.env_for('/v3/apps').merge('REMOTE_ADDR' => '127.0.0.1')
            first_client = env.merge('HTTP_X_FORWARDED_FOR' => '198.51.100.7, 203.0.113.43, 10.0.0.2')
            second_client = env.merge('HTTP_X_FORWARDED_FOR' => '198.51.100.7, 203.0.113.44, 10.0.0.2')
            250.times { middleware.call(first_client) }

            expect(middleware.call(first_client).first).to eq(429)
            expect(middleware.call(second_client).first).to eq(401)
          end
        end

        context 'without a trusted IP or transport peer' do
          let(:client_headers) { {} }
          let(:remote_addr) { nil }
          let(:forwarded_client_ip) { nil }

          it_behaves_like 'enforces the unauthenticated limit'
        end

        it 'keeps different honest clients in separate buckets' do
          env = Rack::MockRequest.env_for('/v3/apps').merge('REMOTE_ADDR' => '10.0.0.1')
          250.times { middleware.call(env.merge('HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42')) }

          expect(middleware.call(env.merge('HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.42')).first).to eq(429)
          expect(middleware.call(env.merge('HTTP_X_CF_TRUE_CLIENT_IP' => '203.0.113.43')).first).to eq(401)
        end
      end

      context 'when user has admin or admin_read_only scopes' do
        before do
          allow(VCAP::CloudController::SecurityContext).to receive(:admin_read_only?).and_return(true)
        end

        context 'when admin_limit is -1 (default, unlimited)' do
          it 'does not rate limit' do
            2.times { middleware.call(user_1_env) }
            status, response_headers, = middleware.call(user_1_env)
            expect(response_headers).not_to include('X-RateLimit-Remaining')
            expect(status).to eq(200)
            expect(app).to have_received(:call).at_least(:once)
            expect(expiring_request_counter).not_to have_received(:increment)
          end
        end

        context 'when admin_limit is set to a positive value' do
          let(:per_process_admin_limit) { 2 }
          let(:global_admin_limit) { 20 }

          it 'rate limits admin users using the admin limits' do
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Limit']).to eq(global_admin_limit.to_s)
          end

          it 'returns 429 when admin limit is exceeded' do
            allow(expiring_request_counter).to receive(:increment).and_return([per_process_admin_limit + 1, expires_in])
            status, = middleware.call(user_1_env.merge('PATH_INFO' => '/v3/foo'))
            expect(status).to eq(429)
          end

          it 'does not rate limit regular users with admin limits' do
            allow(VCAP::CloudController::SecurityContext).to receive_messages(admin_read_only?: false, admin?: false)
            _, response_headers, = middleware.call(user_1_env)
            expect(response_headers['X-RateLimit-Limit']).to eq(global_general_limit.to_s)
          end
        end
      end

      context 'when limit has exceeded' do
        let(:path_info) { '/v3/foo' }
        let(:user_1_env) { { 'cf.user_guid' => 'user-id-1', 'PATH_INFO' => path_info } }

        before do
          allow(expiring_request_counter).to receive(:increment).and_return([per_process_general_limit + 1, expires_in])
        end

        it 'returns 429 response' do
          status, = middleware.call(user_1_env)
          expect(status).to eq(429)
        end

        it 'prevents "X-RateLimit-Remaining" from going lower than zero' do
          allow(expiring_request_counter).to receive(:increment).and_return([per_process_general_limit + 100, expires_in])
          _, response_headers, = middleware.call(user_1_env)
          expect(response_headers['X-RateLimit-Remaining']).to eq('0')
        end

        it 'contains the correct headers' do
          error_presenter = instance_double(ErrorPresenter, to_hash: { foo: 'bar' })
          allow(ErrorPresenter).to receive(:new).and_return(error_presenter)
          _, response_headers, = middleware.call(user_1_env)
          expect(response_headers['Retry-After']).to eq(expires_in.to_s)
          expect(response_headers['Content-Type']).to eq('text/plain; charset=utf-8')
          expect(response_headers['Content-Length']).to eq({ foo: 'bar' }.to_json.length.to_s)
        end

        it 'ends the request' do
          middleware.call(user_1_env)
          expect(app).not_to have_received(:call)
        end

        context 'when the path is /v2/*' do
          let(:path_info) { '/v2/foo' }

          it 'formats the response error in v2 format' do
            _, _, body = middleware.call(user_1_env)
            json_body = Oj.load(body.first)
            expect(json_body).to include(
              'code' => 10_013,
              'description' => 'Rate Limit Exceeded',
              'error_code' => 'CF-RateLimitExceeded'
            )
          end
        end

        context 'when the path is /v3/*' do
          it 'formats the response error in v3 format' do
            _, _, body = middleware.call(user_1_env)
            json_body = Oj.load(body.first)
            expect(json_body['errors'].first).to include(
              'code' => 10_013,
              'detail' => 'Rate Limit Exceeded',
              'title' => 'CF-RateLimitExceeded'
            )
          end
        end

        context 'when the user is unauthenticated' do
          let(:unauthenticated_env) { { 'some' => 'env', 'PATH_INFO' => path_info } }

          it 'suggests they log in' do
            _, response_headers, body = middleware.call(unauthenticated_env)
            expect(response_headers['X-RateLimit-Remaining']).to eq('0')
            json_body = Oj.load(body.first)
            expect(json_body['errors'].first).to include(
              'code' => 10_014,
              'detail' => 'Rate Limit Exceeded: Unauthenticated requests from this IP address have exceeded the limit. Please log in.',
              'title' => 'CF-IPBasedRateLimitExceeded'
            )
          end
        end
      end
    end

    RSpec.describe ExpiringRequestCounter do
      store_implementations = []
      store_implementations << :in_memory   # Test the ExpiringRequestCounter::InMemoryStore
      store_implementations << :mock_redis  # Test the ExpiringRequestCounter::RedisStore with MockRedis

      store_implementations.each do |store_implementation|
        describe store_implementation do
          let(:expiring_request_counter) { ExpiringRequestCounter.new('test') }
          let(:stubbed_expires_in) { 30.minutes.to_i }
          let(:store) { expiring_request_counter.instance_variable_get(:@store) }
          let(:user_guid) { SecureRandom.uuid }
          let(:reset_interval_in_minutes) { 60 }
          let(:logger) { double('logger') }

          before do
            TestConfig.override(redis: { socket: 'foo' }, puma: { max_threads: 123 }) unless store_implementation == :in_memory

            allow(ConnectionPool::Wrapper).to receive(:new).and_call_original
            expiring_request_counter.send(:store) # instantiate counter and store implementation
            allow(expiring_request_counter).to receive(:next_expires_in).and_return(stubbed_expires_in)
          end

          describe '#initialize' do
            it 'sets the @key_prefix' do
              expect(expiring_request_counter.instance_variable_get(:@key_prefix)).to eq('test')
            end

            it 'instantiates the appropriate store class' do
              if store_implementation == :in_memory
                expect(store).to be_a(ExpiringRequestCounter::InMemoryStore)
              else
                expect(store).to be_a(ExpiringRequestCounter::RedisStore)
              end
            end

            it 'uses a connection pool size that equals the maximum puma threads' do
              skip('Not relevant for InMemoryStore') if store_implementation == :in_memory

              expect(ConnectionPool::Wrapper).to have_received(:new).with(size: 123)
            end

            it 'uses a default connection pool size of 1 when puma max threads is not set' do
              skip('Not relevant for InMemoryStore') if store_implementation == :in_memory

              TestConfig.override(redis: { socket: 'foo' }, puma: { max_threads: nil })
              expect(ConnectionPool::Wrapper).to receive(:new).with(size: 1).and_call_original
              ExpiringRequestCounter.new('test').send(:store)
            end
          end

          describe '#increment' do
            it 'calls next_expires_in with the given user guid and reset interval' do
              expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
              expect(expiring_request_counter).to have_received(:next_expires_in).with(user_guid, reset_interval_in_minutes)
            end

            it 'calls @store.increment with the prefixed user guid, stubbed expires_in and given logger' do
              allow(store).to receive(:increment).and_call_original
              expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
              expect(store).to have_received(:increment).with("test:#{user_guid}", stubbed_expires_in, logger)
            end

            it 'returns count=1 and expires_in for a new user' do
              Timecop.freeze do
                count, expires_in = expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
                expect(count).to eq(1)
                expect(expires_in).to eq(stubbed_expires_in)
              end
            end

            it 'returns count=2 and expires_in minus the elapsed time for a recurring user' do
              elapsed_seconds = 10
              Timecop.freeze do
                expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
                Timecop.freeze(elapsed_seconds.seconds.from_now)

                count, expires_in = expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
                expect(count).to eq(2)
                expect(expires_in).to eq(stubbed_expires_in - elapsed_seconds)
              end
            end

            it 'returns count=1 and expires_in in case of a Redis error' do
              skip('Not relevant for InMemoryStore') if store_implementation == :in_memory

              allow_any_instance_of(MockRedis::TransactionWrapper).to receive(:multi).and_raise(Redis::ConnectionError)
              allow_any_instance_of(Redis).to receive(:multi).and_raise(Redis::ConnectionError)
              allow(logger).to receive(:error)

              count, expires_in = expiring_request_counter.increment(user_guid, reset_interval_in_minutes, logger)
              expect(count).to eq(1)
              expect(expires_in).to eq(stubbed_expires_in)
              expect(logger).to have_received(:error).with(/Redis error/)
            end
          end
        end
      end
    end
  end
end
