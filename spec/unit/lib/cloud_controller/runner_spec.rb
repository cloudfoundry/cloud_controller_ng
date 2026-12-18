require 'spec_helper'
require 'cloud_controller/metrics/custom_process_id'

module VCAP::CloudController
  RSpec.describe Runner do
    let(:valid_config_file_path) { File.join(Paths::CONFIG, 'cloud_controller.yml') }
    let(:config_file) { File.new(valid_config_file_path) }
    let(:periodic_updater) { instance_double(VCAP::CloudController::Metrics::PeriodicUpdater) }
    let(:request_metrics) { instance_double(VCAP::CloudController::Metrics::RequestMetrics) }
    let(:routing_api_client) { instance_double(VCAP::CloudController::RoutingApi::Client, router_group_guid: '') }
    let(:metrics_threads) { [] }

    let(:argv) { [] }

    # Runner#initialize calls set_process_type_env which sets
    # ENV['PROCESS_TYPE'] to 'main'. Normally PROCESS_TYPE is unset in the
    # test environment. This leak is harmless today ('main' maps to
    # API_PUMA_MAIN, the same default), but it is still pollution that should
    # be cleaned up.
    around do |example|
      original_process_type = ENV.fetch('PROCESS_TYPE', nil)
      example.run
    ensure
      if original_process_type.nil?
        ENV.delete('PROCESS_TYPE')
      else
        ENV['PROCESS_TYPE'] = original_process_type
      end
    end

    before do
      allow(Steno).to receive(:init)
      allow(CloudController::DependencyLocator.instance).to receive(:routing_api_client).and_return(routing_api_client)
      allow(VCAP::CloudController::Metrics::PeriodicUpdater).to receive(:new).and_return(periodic_updater)
      allow(VCAP::CloudController::Metrics::RequestMetrics).to receive(:new).and_return(request_metrics)
      allow(periodic_updater).to receive(:setup_updates)
      allow(VCAP::PidFile).to receive(:new) { double(:pidfile, unlink_at_exit: nil) }
      allow_any_instance_of(VCAP::CloudController::ApiMetricsWebserver).to receive(:start)
      allow(Thread).to receive(:new).and_wrap_original do |original, *args, &block|
        original.call(*args, &block).tap { |thread| metrics_threads << thread }
      end
    end

    after do
      # Finish metrics startup while this example's mocks are still installed.
      metrics_threads.each(&:join)
      VCAP::AppLogEmitter.instance_variable_set(:@emitter, nil)
      VCAP::AppLogEmitter.instance_variable_set(:@logger, nil)
    end

    subject do
      Runner.new(argv + ['-c', config_file.path])
    end

    describe '#run!' do
      let(:server) { double(:server, start!: nil) }

      before do
        allow(VCAP::CloudController::PumaRunner).to receive(:new).and_return(server)
      end

      it 'creates a pidfile' do
        expect(VCAP::PidFile).to receive(:new).with('/tmp/cloud_controller.pid')
        subject.run!
      end

      it 'starts the web server' do
        subject.run!
        expect(server).to have_received(:start!).once
      end
    end

    describe '#initialize' do
      it 'sets environment variable `PROCESS_TYPE` to `main`' do
        subject

        expect(ENV.fetch('PROCESS_TYPE')).to eq('main')
      end

      describe 'setting max db connections per process for puma' do
        context 'when max db connections per process value is specified' do
          before do
            TestConfig.override(webserver: 'puma', puma: { max_db_connections_per_process: 10 })
            allow(Config).to receive(:load_from_file).and_return(TestConfig.config_instance)
          end

          it 'overrides the db max_connections' do
            expect(DB).to receive(:load_models).with(hash_including(max_connections: 10), an_instance_of(Steno::Logger))

            subject
          end
        end

        context 'when max db connections per process value is not specified' do
          before do
            TestConfig.override(webserver: 'puma')
            allow(Config).to receive(:load_from_file).and_return(TestConfig.config_instance)
          end

          it 'renders the default value from cc_ng' do
            expect(DB).to receive(:load_models).with(hash_including(max_connections: 42), an_instance_of(Steno::Logger))

            subject
          end
        end
      end

      it 'registers a log counter with the component' do
        log_counter = Steno::Sink::Counter.new
        allow(Steno::Sink::Counter).to receive(:new).and_return(log_counter)

        expect(Steno).to receive(:init) do |steno_config|
          expect(steno_config.sinks).to include log_counter
        end

        subject
      end

      it 'sets up database' do
        expect(DB).to receive(:load_models)
        subject
      end

      it 'configures components' do
        expect_any_instance_of(Config).to receive(:configure_components)
        subject
      end

      it 'sets up loggregator emitter' do
        loggregator_emitter = instance_double(LoggregatorEmitter::Client)
        expect(LoggregatorEmitter::Client).to receive(:new).and_return(loggregator_emitter)
        expect(VCAP::AppLogEmitter).to receive(:emitter=).with(loggregator_emitter)
        subject
      end

      context 'when fluent is configured' do
        let(:fluent_logger) { double(:fluent_logger) }
        let(:config_file) do
          config = YAMLConfig.safe_load_file(valid_config_file_path)
          config['fluent'] ||= {
            'host' => 'localhost',
            'port' => 24_224
          }
          file = Tempfile.new('config')
          file.write(YAML.dump(config))
          file.rewind
          file
        end

        it 'sets up fluent emitter' do
          expect(::Fluent::Logger::FluentLogger).to receive(:new).and_return(fluent_logger)
          expect(VCAP::AppLogEmitter).to receive(:fluent_emitter=).with(instance_of(VCAP::FluentEmitter))
          subject
        end
      end

      it 'builds a rack app with request metrics and request logs handlers' do
        builder = instance_double(RackAppBuilder)
        allow(RackAppBuilder).to receive(:new).and_return(builder)
        request_logs = double(:request_logs)
        allow(VCAP::CloudController::Logs::RequestLogs).to receive(:new).and_return(request_logs)
        expect(builder).to receive(:build).with(anything, request_metrics,
                                                request_logs).and_return(double(:app))
        subject
      end

      it 'sets a local ip in the host system' do
        expect_any_instance_of(VCAP::HostSystem).to receive(:local_ip).and_return('some_local_ip')
        subject
      end

      it 'sets up logging before creating a logger' do
        steno_configurer = instance_double(StenoConfigurer)
        logger = Steno.logger('logger')
        allow(StenoConfigurer).to receive(:new).and_return(steno_configurer)

        logging_configuration_time = nil
        logger_creation_time = nil

        allow(steno_configurer).to receive(:configure) do
          logging_configuration_time ||= Time.now
        end

        allow(Steno).to receive(:logger) do |_|
          logger_creation_time ||= Time.now
          logger
        end

        subject

        expect(logging_configuration_time).to be < logger_creation_time
      end

      it 'sets up telemetry logging' do
        allow(TelemetryLogger).to receive(:init)

        subject

        expect(TelemetryLogger).to have_received(:init).once
      end

      context 'telemetry logging disabled' do
        let(:config_file) do
          config = YAMLConfig.safe_load_file(valid_config_file_path)
          config.delete('telemetry_log_path')
          file = Tempfile.new('config')
          file.write(YAML.dump(config))
          file.rewind
          file
        end

        it 'sets up telemetry logging with nil logger' do
          allow(TelemetryLogger).to receive(:init)

          subject

          expect(TelemetryLogger).not_to have_received(:init)
        end
      end

      it 'sets up the blobstore buckets' do
        droplet_blobstore = instance_double(CloudController::Blobstore::Client, ensure_bucket_exists: nil)
        package_blobstore = instance_double(CloudController::Blobstore::Client, ensure_bucket_exists: nil)
        resource_blobstore = instance_double(CloudController::Blobstore::Client, ensure_bucket_exists: nil)
        buildpack_blobstore = instance_double(CloudController::Blobstore::Client, ensure_bucket_exists: nil)

        expect(CloudController::DependencyLocator.instance).to receive(:droplet_blobstore).and_return(droplet_blobstore)
        expect(CloudController::DependencyLocator.instance).to receive(:package_blobstore).and_return(package_blobstore)
        expect(CloudController::DependencyLocator.instance).to receive(:global_app_bits_cache).and_return(resource_blobstore)
        expect(CloudController::DependencyLocator.instance).to receive(:buildpack_blobstore).and_return(buildpack_blobstore)

        subject

        expect(droplet_blobstore).to have_received(:ensure_bucket_exists)
        expect(package_blobstore).to have_received(:ensure_bucket_exists)
        expect(resource_blobstore).to have_received(:ensure_bucket_exists)
        expect(buildpack_blobstore).to have_received(:ensure_bucket_exists)
      end

      describe 'argument parsing' do
        subject { Runner.new(argv_options) }
        let(:argv_options) { [] }

        describe 'Configuration File' do
          ['-c', '--config'].each do |flag|
            describe flag do
              let(:argv_options) { [flag, config_file.path] }

              it "sets ENV['NEW_RELIC_ENV'] to production" do
                ENV.delete('NEW_RELIC_ENV')
                expect { subject }.to change { ENV.fetch('NEW_RELIC_ENV', nil) }.from(nil).to('production')
              end

              it 'sets the configuration file' do
                expect(subject.secrets_file).to be_nil
                expect(subject.config_file).to eq(config_file.path)
              end
            end
          end
        end

        describe 'Configuration File with Optional Secrets Files' do
          let(:secrets_file) do
            file = Tempfile.new('secrets_file.yml')
            file.write(YAML.dump({ 'cloud_controller_username_lookup_client_secret' => secret_value_file.path }))
            file.close
            file
          end
          let(:secret_value_file) do
            file = Tempfile.new('secret_value_file')
            file.write('some-password')
            file.close
            file
          end

          ['-s', '--secrets'].each do |flag|
            describe flag do
              let(:argv_options) { ['-c', config_file.path, flag, secrets_file.path] }

              it 'merges the values the secrets file references into the main config' do
                expect(subject.secrets_file).to eq(secrets_file.path)
                expect(subject.config.get(:cloud_controller_username_lookup_client_secret)).to eq('some-password')
              end
            end
          end
        end
      end

      describe 'separate webserver for metrics' do
        let(:test_config_overrides) { {} }

        before do
          TestConfig.override(**test_config_overrides)
          allow(Config).to receive(:load_from_file).and_return(TestConfig.config_instance)
        end

        context 'when the webserver is puma' do
          let(:test_config_overrides) { super().merge(webserver: 'puma') }

          it 'starts the MetricsWebserver' do
            expect(ApiMetricsWebserver).to receive(:new).and_call_original
            expect_any_instance_of(ApiMetricsWebserver).to receive(:start)

            subject
          end

          context 'when a local worker has already opened its metrics' do
            let(:metrics_tmpdir) { Dir.mktmpdir('startup-metrics') }
            let(:test_config_overrides) { super().merge(directories: { tmpdir: metrics_tmpdir }) }

            around do |example|
              original_store = Prometheus::Client.config.data_store
              original_index = ENV.fetch('INDEX', nil)
              example.run
            ensure
              Prometheus::Client.config.data_store = original_store
              ENV['INDEX'] = original_index
              FileUtils.remove_entry(metrics_tmpdir)
            end

            it 'keeps worker metric writes visible after API startup resets its own metrics' do
              metrics_dir = File.join(metrics_tmpdir, 'prometheus')
              Prometheus::Client.config.data_store = Prometheus::Client::DataStores::DirectFileStore.new(dir: metrics_dir)
              ENV['PROCESS_TYPE'] = 'main'
              ENV.delete('INDEX')
              api_registry = Prometheus::Client::Registry.new
              api_counter = api_registry.counter(:cc_storage_cli_operations_total, docstring: 'Storage CLI operations', labels: %i[operation exit_code])
              api_counter.increment(by: 3, labels: { operation: 'put', exit_code: '0' })

              ENV['PROCESS_TYPE'] = 'puma_worker'
              ENV['INDEX'] = '1'
              worker_registry = Prometheus::Client::Registry.new
              worker_counter = worker_registry.counter(:cc_storage_cli_operations_total, docstring: 'Storage CLI operations', labels: %i[operation exit_code])
              worker_counter.increment(labels: { operation: 'put', exit_code: '0' })
              ENV.delete('INDEX')
              allow_any_instance_of(ApiMetricsWebserver).to receive(:start)

              subject

              ENV['PROCESS_TYPE'] = 'puma_worker'
              ENV['INDEX'] = '1'
              worker_counter.increment(labels: { operation: 'put', exit_code: '0' })

              expect(worker_counter.values).to eq({ { operation: 'put', exit_code: '0' } => 2.0 })
            end
          end
        end
      end
    end
  end
end
