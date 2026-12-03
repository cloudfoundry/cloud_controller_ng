require 'spec_helper'
require 'actions/v2/services/service_binding_create'

module VCAP::CloudController
  RSpec.describe ServiceBindingCreate do
    RSpec::Matchers.define_negated_matcher :not_change, :change

    describe '#create' do
      subject(:service_binding_create) { ServiceBindingCreate.new(user_audit_info) }
      let(:user_audit_info) { instance_double(UserAuditInfo).as_null_object }
      let(:volume_mount_services_enabled) { true }

      let(:service) { create(:service, bindings_retrievable: true) }
      let(:service_plan) { create(:service_plan, service:) }
      let(:app) { create(:app_model) }
      let(:service_instance) { create(:managed_service_instance, space: app.space, service_plan: service_plan) }
      let(:client) { instance_double(VCAP::Services::ServiceBrokers::V2::Client, unbind: {}) }
      let(:accepts_incomplete) { false }
      let(:request) do
        {
          'type' => 'app',
          'name' => 'named-binding',
          'relationships' => {
            'app' => {
              'guid' => app.guid
            },
            'service_instance' => {
              'guid' => service_instance.guid
            },
            'data' => { 'parameters' => arbitrary_parameters }
          }
        }
      end
      let(:message) { ServiceBindingCreateMessage.new(request) }
      let(:service_binding_url_pattern) { %r{/v2/service_instances/#{service_instance.guid}/service_bindings/} }
      let(:logger) { instance_double(Steno::Logger) }
      let(:arbitrary_parameters) { {} }
      let(:binding_params) { {} }

      before do
        allow(VCAP::Services::ServiceClientProvider).to receive(:provide).and_return(client)
        allow(client).to receive(:bind).and_return({ async: false, binding: binding_params, operation: nil })
      end

      # Probes from a separate connection whether another transaction holds a row lock.
      def row_locked?(model_class, guid)
        Thread.new do
          model_class.db.transaction { model_class.where(guid:).for_update.nowait.all }
          false
        rescue Sequel::DatabaseError
          true
        end.value
      end

      context 'without a service account' do
        it 'does not hold the app row lock during the broker request', isolation: :truncation do
          app_guid = app.guid
          app_locked_during_bind = nil
          allow(client).to receive(:bind) do
            app_locked_during_bind = row_locked?(AppModel, app_guid)
            { async: false, binding: {}, operation: nil }
          end

          binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(app_locked_during_bind).to be(false)
          expect(binding.reload.service_account_guid).to be_nil
        end
      end

      context 'with a service account' do
        let(:app) { create(:app_model, space: create(:space, :with_service_account_prefix)) }
        let(:account) { ServiceAccountModel.create(name: 'broker-worker', space: app.space, status: 'ready') }

        before { app.update(service_account: account) }

        it 'captures the account before the broker request and persists the same identity' do
          expect(client).to receive(:bind) do |binding, **|
            expect(binding.service_account_guid).to eq(account.guid)
            expect(binding).to be_new
            { async: false, binding: {}, operation: nil }
          end

          binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(binding.reload.service_account_guid).to eq(account.guid)
        end

        it 'does not hold app or account row locks during the broker request', isolation: :truncation do
          app_guid = app.guid
          account_guid = account.guid
          locks_during_bind = nil
          allow(client).to receive(:bind) do
            locks_during_bind = { app: row_locked?(AppModel, app_guid), account: row_locked?(ServiceAccountModel, account_guid) }
            { async: false, binding: {}, operation: nil }
          end

          binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(locks_during_bind).to eq({ app: false, account: false })
          expect(binding.reload.service_account_guid).to eq(account_guid)
        end

        it 'rejects a revoked entitlement before contacting the broker' do
          account.remove_all_entitled_spaces

          expect do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
          end.to raise_error(Sequel::ValidationFailed, /entitled/)
          expect(client).not_to have_received(:bind)
          expect(ServiceBinding.count).to eq(0)
        end

        context 'when the captured identity changes during the broker request', isolation: :truncation do
          let(:app_guid) { app.guid }
          let(:account_guid) { account.guid }
          let(:writers) { [] }

          # Joined after the example so a writer blocked by a lock can finish once the creator's transaction ends.
          after { writers.each(&:join) }

          # Commits a concurrent change from a separate connection while the broker request is in flight.
          def commit_concurrently(&)
            writers << (writer = Thread.new(&))
            raise 'concurrent change blocked by a lock held across the broker request' unless writer.join(5)

            writer.value
          end

          it 'rejects the binding and unbinds at the broker when the app account is unassigned' do
            allow(client).to receive(:bind) do
              commit_concurrently { AppAssignServiceAccount.new(double(can_write_to_active_space?: true)).assign(AppModel.first(guid: app_guid), nil) }
              { async: false, binding: {}, operation: nil }
            end

            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error(Sequel::ValidationFailed, /service account/)

            expect(client).to have_received(:unbind)
            expect(ServiceBinding.count).to eq(0)
            expect(app.reload.service_account_guid).to be_nil
          end

          it 'rejects the binding and unbinds at the broker when the app space entitlement is revoked' do
            allow(client).to receive(:bind) do
              commit_concurrently { ServiceAccountModel.first(guid: account_guid).remove_all_entitled_spaces }
              { async: false, binding: {}, operation: nil }
            end

            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error(Sequel::ValidationFailed, /entitled/)

            expect(client).to have_received(:unbind)
            expect(ServiceBinding.count).to eq(0)
          end
        end

        it 'does not recapture a later assignment after the broker has received the original identity' do
          original_guid = account.guid
          expect(client).to receive(:bind) do |binding, **|
            expect(binding.service_account_guid).to eq(original_guid)
            # A stale caller object must not replace the identity captured under lock.
            binding.app.service_account = nil
            { async: false, binding: {}, operation: nil }
          end

          binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(binding.reload.service_account_guid).to eq(original_guid)
        end
      end

      context 'when the service broker does not include any additional binding parameters' do
        it 'creates a plain old Service Binding' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
          expect(service_binding.type).to eq('app')
          expect(service_binding.name).to eq('named-binding')
          expect(service_binding.syslog_drain_url).to be_nil
          expect(service_binding.volume_mounts).to be_nil
        end
      end

      context 'when the service broker includes a credentials parameter in the binding response' do
        let(:expected_credentials) do
          {
            'uri' => 'fake-service://general-kenobi:hello-there@fake-host:3306/fake-dbname',
            'username' => 'general-kenobi',
            'password' => 'hello-there'
          }
        end
        let(:binding_params) do
          {
            credentials: expected_credentials
          }
        end

        it 'ignores the route_service_url and creates the Service Binding' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
          expect(service_binding.credentials).to eq(expected_credentials)
        end
      end

      context 'when the service broker includes an unexpected binding parameter' do
        let(:binding_params) { { unexpected: 'very' } }

        it 'ignores the unexpected parameter and creates the Service Binding' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
        end
      end

      context 'when the service broker includes a route_service_url parameter in the binding response' do
        let(:binding_params) do
          {
            credentials: {
              'uri' => 'fake-service://general-kenobi:hello-there@fake-host:3306/fake-dbname',
              'username' => 'general-kenobi',
              'password' => 'hello-there'
            },
            route_service_url: 'https://logging-route-service.example.com'
          }
        end

        it 'ignores the route_service_url and creates the Service Binding' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
        end
      end

      context 'when the service broker includes a syslog_drain_url parameter in the binding response' do
        let(:expected_syslog_drain_url) { 'https://syslog-drain.example.com' }
        let(:binding_params) do
          {
            syslog_drain_url: expected_syslog_drain_url
          }
        end

        it 'creates the Service Binding and sets the syslog_drain_url' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
          expect(service_binding.syslog_drain_url).to eq(expected_syslog_drain_url)
        end
      end

      context 'when the service broker includes a volume_mounts parameter in the binding response' do
        let(:expected_volume_mount_1) do
          { 'device_type' => 'none', 'device' => { 'volume_id' => 'olympus' }, 'mode' => 'none', 'container_dir' => 'none', 'driver' => 'none' }
        end
        let(:expected_volume_mount_2) do
          { 'device_type' => 'none', 'device' => { 'volume_id' => 'nikon' }, 'mode' => 'none', 'container_dir' => 'none', 'driver' => 'none' }
        end
        let(:binding_params) do
          {
            volume_mounts: [expected_volume_mount_1, expected_volume_mount_2]
          }
        end

        it 'creates the Service Binding and sets the volume_mounts' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
          expect(service_binding.volume_mounts).to contain_exactly(expected_volume_mount_1, expected_volume_mount_2)
        end
      end

      context 'when the service broker includes multiple parameters in the binding response' do
        let(:expected_syslog_drain_url) { 'https://syslog-drain.example.com' }
        let(:expected_credentials) do
          {
            'uri' => 'fake-service://general-kenobi:hello-there@fake-host:3306/fake-dbname',
            'username' => 'general-kenobi',
            'password' => 'hello-there'
          }
        end
        let(:binding_params) do
          {
            credentials: expected_credentials,
            syslog_drain_url: expected_syslog_drain_url
          }
        end

        it 'includes them all on the Service Binding' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          expect(ServiceBinding.count).to eq(1)
          expect(service_binding.app_guid).to eq(app.guid)
          expect(service_binding.service_instance_guid).to eq(service_instance.guid)
          expect(service_binding.credentials).to eq(expected_credentials)
          expect(service_binding.syslog_drain_url).to eq(expected_syslog_drain_url)
        end
      end

      describe 'audit events' do
        it 'creates an audit.service_binding.create event' do
          service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

          event = Event.last
          expect(event.type).to eq('audit.service_binding.create')
          expect(event.actee).to eq(service_binding.guid)
          expect(event.actee_type).to eq('service_binding')
          expect(event.metadata['manifest_triggered']).to be_nil
        end

        context 'when the binding is created by applying a manifest' do
          subject(:service_binding_create) { ServiceBindingCreate.new(user_audit_info, manifest_triggered: true) }

          it 'tags the event as manifest triggered' do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

            event = Event.last
            expect(event.metadata['manifest_triggered']).to be(true)
          end
        end
      end

      context 'when the instance has another operation in progress' do
        it 'fails' do
          create(:service_instance_operation, service_instance_id: service_instance.id, state: 'in progress')

          expect do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
          end.to raise_error do |e|
            expect(e).to be_a(CloudController::Errors::ApiError)
            expect(e.message).to include('in progress')
          end
        end
      end

      context 'when the service is not bindable' do
        before do
          service_instance.service.bindable = false
          service_instance.service.save
        end

        it 'raises ServiceInstanceNotBindable' do
          expect do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
          end.to raise_error(ServiceBindingCreate::ServiceInstanceNotBindable)
        end
      end

      context 'when the service binding is invalid' do
        before do
          allow_any_instance_of(ServiceBinding).to receive(:valid?).and_return(false)
        end

        it 'raises InvalidServiceBinding' do
          expect do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
          end.to raise_error(ServiceBindingCreate::InvalidServiceBinding)
        end
      end

      context 'when volume mount services are disabled and the service requires volume_mount' do
        let(:volume_mount_services_enabled) { false }
        let(:service_instance) { create(:managed_service_instance, :volume_mount, space_guid: app.space.guid) }

        it 'raises a VolumeMountServiceDisabled error' do
          expect do
            service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
          end.to raise_error ServiceBindingCreate::VolumeMountServiceDisabled
        end
      end

      context 'when the app and service instance are in different spaces' do
        let(:app) { create(:app_model, space: create(:space)) }
        let(:service_instance) { create(:managed_service_instance, space: create(:space)) }

        context 'when the service instance has not been shared into the app space' do
          it 'raises a SpaceMismatch error' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error ServiceBindingCreate::SpaceMismatch
          end
        end

        context 'when the service instance has been shared into the app space' do
          before do
            service_instance.add_shared_space(app.space)
          end

          it 'creates the service binding' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to change(ServiceBinding, :count).by 1
          end
        end
      end

      context 'when accepts_incomplete is set to true' do
        let(:accepts_incomplete) { true }

        it 'passes the accepts_incomplete parameter to the broker client' do
          expect(client).to receive(:bind).with(instance_of(VCAP::CloudController::ServiceBinding), arbitrary_parameters: anything, accepts_incomplete: true)
          service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
        end

        context 'and the broker responds asynchronously' do
          before do
            allow(client).to receive(:bind).and_return({ async: true, binding: {}, operation: '123' })
          end

          it 'returns the binding operation' do
            service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            expect(ServiceBinding.count).to eq(1)
            expect(ServiceBindingOperation.count).to eq(1)
            expect(service_binding.last_operation.state).to eq('in progress')
          end

          it 'service binding operation has broker provided operation' do
            service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            expect(service_binding.last_operation.broker_provided_operation).to eq('123')
          end

          it 'service binding operation has type create' do
            service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            expect(service_binding.last_operation.type).to eq('create')
          end

          it 'expect to fetch last operation' do
            service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            expect(service_binding.last_operation.state).to eq('in progress')
          end

          it 'creates an audit.service_binding.start_create event' do
            service_binding = service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)

            event = Event.last
            expect(event.type).to eq('audit.service_binding.start_create')
            expect(event.actee).to eq(service_binding.guid)
            expect(event.actee_type).to eq('service_binding')
          end

          it 'enqueues a fetch job' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to change(Delayed::Job, :count).from(0).to(1)

            expect(Delayed::Job.first).to be_a_fully_wrapped_job_of Jobs::Services::ServiceBindingStateFetch
            expect(Delayed::Job.first.queue).to eq(Jobs::Queues.generic)
          end

          context 'when the create ServiceBindingOperation fails' do
            before do
              allow(ServiceBindingOperation).to receive(:create).and_raise('failed')
            end

            it 'does not insert binding when the operation fails to create' do
              expect do
                service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
              end.to raise_error('failed').and not_change(ServiceBinding, :count)
            end

            it 'attempts to unbind without using the database' do
              expect_any_instance_of(DatabaseErrorServiceResourceCleanup).to receive(:attempt_unbind)

              expect do
                service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
              end.to raise_error('failed')

              expect(client).to have_received(:bind)
            end
          end

          context 'when bindings_retrievable is false' do
            let(:service) { create(:service, bindings_retrievable: false) }

            it 'raises an error' do
              expect do
                service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
              end.to raise_error(ServiceBindingCreate::ServiceBrokerInvalidBindingsRetrievable)
            end

            it 'attempts to unbind without using the database' do
              expect_any_instance_of(DatabaseErrorServiceResourceCleanup).to receive(:attempt_unbind)

              begin
                service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
              rescue ServiceBindingCreate::ServiceBrokerInvalidBindingsRetrievable
                # tested elsewhere
              end
            end
          end
        end
      end

      context 'when accepts_incomplete is set to false' do
        let(:accepts_incomplete) { false }

        it 'passes the accepts_incomplete parameter to the broker client' do
          expect(client).to receive(:bind).with(instance_of(VCAP::CloudController::ServiceBinding), arbitrary_parameters: anything, accepts_incomplete: false)
          service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
        end

        context 'and the broker responds asynchronously' do
          before do
            allow(client).to receive(:bind).and_return({ async: true, binding: {}, operation: '123' })
          end

          it 'raises an error' do
            expect_any_instance_of(DatabaseErrorServiceResourceCleanup).to receive(:attempt_unbind)

            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error(ServiceBindingCreate::ServiceBrokerRespondedAsyncWhenNotAllowed).
              and not_change(ServiceBinding, :count)
          end
        end
      end

      describe 'orphan mitigation situations' do
        context 'when the broker returns an error on creation' do
          before do
            allow(client).to receive(:bind).and_raise('meow')
          end

          it 'does not create a binding' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error 'meow'

            expect(ServiceBinding.count).to eq 0
          end
        end

        context 'when broker request is successful but the database fails to save the binding (Hail Mary)' do
          before do
            stub_bind(service_instance)
            stub_request(:delete, service_binding_url_pattern)

            allow(service_binding_create).to receive(:logger).and_return(logger)
            allow_any_instance_of(ServiceBinding).to receive(:save).and_raise('meow')
            allow(logger).to receive(:error)
            allow(logger).to receive(:info)
          end

          it 'immediately attempts to unbind the service instance' do
            expect_any_instance_of(DatabaseErrorServiceResourceCleanup).to receive(:attempt_unbind)

            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error('meow')

            expect(client).to have_received(:bind)
          end

          it 'does not try to enqueue a delayed job for orphan mitigation' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error('meow')

            orphan_mitigating_job = Delayed::Job.first
            expect(orphan_mitigating_job).to be_nil
          end

          it 'logs that the unbind failed' do
            expect do
              service_binding_create.create(app, service_instance, message, volume_mount_services_enabled, accepts_incomplete)
            end.to raise_error('meow')

            expect(logger).to have_received(:error).with(/Failed to save/)
          end
        end
      end
    end
  end
end
