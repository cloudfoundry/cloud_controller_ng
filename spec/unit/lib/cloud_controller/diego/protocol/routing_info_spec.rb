require 'spec_helper'

module VCAP::CloudController
  module Diego
    class Protocol
      RSpec.describe RoutingInfo do
        describe 'routing_info' do
          subject(:routing_info) { RoutingInfo.new(process) }
          let(:ri) { routing_info.routing_info }

          let(:org) { create(:organization) }
          let(:space_quota) { create(:space_quota_definition, organization: org) }
          let(:space) { create(:space, organization: org, space_quota_definition: space_quota) }
          let(:domain) { create(:private_domain, name: 'mydomain.com', owning_organization: org) }
          let(:process) { ProcessModelFactory.make(space: space, diego: true) }
          let(:route_without_service) { create(:route, host: 'host2', domain: domain, space: space, path: '/my%20path') }
          let(:route_with_service) do
            route            = create(:route, host: 'myhost', domain: domain, space: space, path: '/my%20path')
            service_instance = create(:managed_service_instance, :routing, space:)
            create(:route_binding, route:, service_instance:)
            route
          end

          let(:router_group_guid) { 'router-group-guid-1' }
          let(:router_group_type) { 'tcp' }
          let(:routing_api_client) { instance_double(VCAP::CloudController::RoutingApi::Client, router_group:) }
          let(:router_group) do
            VCAP::CloudController::RoutingApi::RouterGroup.new({
                                                                 'guid' => router_group_guid,
                                                                 'type' => router_group_type,
                                                                 'name' => 'router-group-1'
                                                               })
          end

          before do
            TestConfig.override(kubernetes: nil)
            allow_any_instance_of(RouteValidator).to receive(:validate)
            allow_any_instance_of(SharedDomain).to receive(:routing_api_client).and_return(routing_api_client)
            allow(routing_api_client).to receive(:router_groups).and_return([router_group])
          end

          context 'http routes' do
            context 'with protocol' do
              before do
                create(:route_mapping_model, app: process.app, route: route_with_service, process_type: process.type, app_port: ProcessModel::NO_APP_PORT_SPECIFIED,
                                             protocol: 'http2')
                create(:route_mapping_model, app: process.app, route: route_without_service, process_type: process.type, app_port: ProcessModel::NO_APP_PORT_SPECIFIED)
              end

              it 'returns the mapped http routes associated with the app with protocol' do
                expected_http = [
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 8080, 'protocol' => 'http2', 'options' => {} },
                  { 'hostname' => route_without_service.uri, 'port' => 8080, 'protocol' => 'http1', 'options' => {} }
                ]

                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to match_array expected_http
              end
            end

            context 'with no app ports specified in route mapping' do
              before do
                create(:route_mapping_model, app: process.app, route: route_with_service, process_type: process.type, app_port: ProcessModel::NO_APP_PORT_SPECIFIED)
                create(:route_mapping_model, app: process.app, route: route_without_service, process_type: process.type, app_port: ProcessModel::NO_APP_PORT_SPECIFIED)
              end

              context 'and app has no ports' do
                it 'returns the mapped http routes associated with the app with a default of port 8080' do
                  expected_http = [
                    { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 8080, 'protocol' => 'http1', 'options' => {} },
                    { 'hostname' => route_without_service.uri, 'port' => 8080, 'protocol' => 'http1', 'options' => {} }
                  ]

                  expect(ri.keys).to match_array %w[http_routes internal_routes]
                  expect(ri['http_routes']).to match_array expected_http
                end
              end

              context 'and app has ports' do
                let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [7890, 8080]) }

                it 'uses the first port available on the app' do
                  expected_http = [
                    { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 7890, 'protocol' => 'http1', 'options' => {} },
                    { 'hostname' => route_without_service.uri, 'port' => 7890, 'protocol' => 'http1', 'options' => {} }
                  ]

                  expect(ri.keys).to match_array %w[http_routes internal_routes]
                  expect(ri['http_routes']).to match_array expected_http
                end
              end

              describe 'docker ports' do
                let(:parent_app) { create(:app_model, :docker, space:) }
                let(:process) { create(:process_model, app: parent_app, diego: true, state: ProcessModel::STARTED) }
                let(:droplet) do
                  create(:droplet_model, :docker,
                         state: DropletModel::STAGED_STATE,
                         app: parent_app,
                         execution_metadata: execution_metadata,
                         docker_receipt_image: 'foo/bar',
                         package: create(:package_model, app: parent_app))
                end

                before do
                  parent_app.update(droplet_guid: droplet.guid)
                  process.reload
                end

                context 'when the app has no docker ports' do
                  let(:execution_metadata) { '{}' }

                  it 'uses 8080 as a default' do
                    expected_http = [
                      { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 8080, 'protocol' => 'http1', 'options' => {} },
                      { 'hostname' => route_without_service.uri, 'port' => 8080, 'protocol' => 'http1', 'options' => {} }
                    ]

                    expect(ri.keys).to match_array %w[http_routes internal_routes]
                    expect(ri['http_routes']).to match_array expected_http
                  end
                end

                context 'and app has docker ports' do
                  let(:execution_metadata) { '{"ports":[{"Port":1024, "Protocol":"tcp"}, {"Port":4444, "Protocol":"udp"},{"Port":1025, "Protocol":"tcp"}]}' }

                  it 'uses the first docker port available on the app' do
                    expected_http = [
                      { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 1024, 'protocol' => 'http1', 'options' => {} },
                      { 'hostname' => route_without_service.uri, 'port' => 1024, 'protocol' => 'http1', 'options' => {} }
                    ]

                    expect(ri.keys).to match_array %w[http_routes internal_routes]
                    expect(ri['http_routes']).to match_array expected_http
                  end

                  context 'when there is a newer droplet (e.g. due to a canceled deployment)' do
                    before do
                      create(:droplet_model, app: parent_app, created_at: droplet.created_at + 1, set_as_current_droplet: false)
                    end

                    it 'still uses the correct docker port' do
                      expect(ri['http_routes'][0]['port']).to eq(1024)
                    end
                  end
                end
              end
            end

            context 'with app port specified in route mapping' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [9090]) }
              let!(:route_mapping) { create(:route_mapping_model, app: process.app, route: route_with_service, app_port: 9090) }

              it 'returns the app port in routing info' do
                expected_http = [
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 9090, 'protocol' => 'http1', 'options' => {} }
                ]

                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to match_array expected_http
              end
            end

            context 'with multiple route mapping to same route with different app ports' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [8080, 9090]) }
              let!(:route_mapping1) { create(:route_mapping_model, app: process.app, route: route_with_service, app_port: 8080) }
              let!(:route_mapping2) { create(:route_mapping_model, app: process.app, route: route_with_service, app_port: 9090) }

              it 'returns the app port in routing info' do
                expected_http = [
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 8080, 'protocol' => 'http1', 'options' => {} },
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 9090, 'protocol' => 'http1', 'options' => {} }
                ]

                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to match_array expected_http
              end
            end

            context 'with multiple route mapping to different route with same app port' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [9090]) }
              let!(:route_mapping1) { create(:route_mapping_model, app: process.app, route: route_without_service, app_port: 9090) }
              let!(:route_mapping2) { create(:route_mapping_model, app: process.app, route: route_with_service, app_port: 9090) }

              it 'returns the app port in routing info' do
                expected_http = [
                  { 'hostname' => route_without_service.uri, 'port' => 9090, 'protocol' => 'http1', 'options' => {} },
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 9090, 'protocol' => 'http1', 'options' => {} }
                ]

                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to match_array expected_http
              end
            end

            context 'with multiple route mapping to different route with different app ports' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [8080, 9090]) }
              let!(:route_mapping1) { create(:route_mapping_model, app: process.app, route: route_without_service, app_port: 8080) }
              let!(:route_mapping2) { create(:route_mapping_model, app: process.app, route: route_with_service, app_port: 9090) }

              it 'returns the app port in routing info' do
                expected_http = [
                  { 'hostname' => route_without_service.uri, 'port' => 8080, 'protocol' => 'http1', 'options' => {} },
                  { 'hostname' => route_with_service.uri, 'route_service_url' => route_with_service.route_service_url, 'port' => 9090, 'protocol' => 'http1', 'options' => {} }
                ]
                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to match_array expected_http
              end
            end

            context 'with multiple route mapping to the same route with different apps' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true) }
              let(:process2) { ProcessModelFactory.make(space: space, diego: true) }
              let!(:route_mapping1) { create(:route_mapping_model, app: process.app, route: route_without_service) }
              let!(:route_mapping2) { create(:route_mapping_model, app: process2.app, route: route_without_service) }

              it 'returns only one route without duplications' do
                expected_http = { 'hostname' => route_without_service.uri, 'port' => 8080, 'protocol' => 'http1', 'options' => {} }

                expect(ri.keys).to match_array %w[http_routes internal_routes]
                expect(ri['http_routes']).to contain_exactly expected_http
              end
            end

            context 'when using a router group' do
              let(:router_group_type) { 'http' }
              let(:domain) { create(:shared_domain, name: 'httpdomain.com', router_group_guid: router_group_guid) }
              let(:http_route) { create(:route, domain: domain, space: space, port: 8080) }
              let!(:route_mapping) { create(:route_mapping_model, app: process.app, route: http_route) }

              it 'returns the router group guid in the http routing info' do
                expect(ri.keys).to contain_exactly('http_routes', 'internal_routes')
                hr = ri['http_routes'][0]
                expect(hr.keys).to contain_exactly('router_group_guid', 'port', 'hostname', 'protocol', 'options')
                expect(hr['router_group_guid']).to eql(domain.router_group_guid)
                expect(hr['port']).to eql(http_route.port)
                expect(hr['hostname']).to match(/host-[0-9]+\.#{domain.name}/)
              end
            end

            context 'when internal routes exist' do
              let(:shared_internal_domain) { create(:shared_domain, name: 'apps.internal', internal: true) }
              let!(:internal_route) { create(:route, host: 'myroute', domain: shared_internal_domain) }

              before do
                create(:route_mapping_model, app: process.app, route: internal_route, process_type: process.type)
              end

              it 'does not include the internal routes' do
              end
            end

            context 'when the route domain has enforce_route_policies enabled' do
              let(:valid_uuid) { '11111111-2222-3333-4444-555555555555' }
              let(:enforce_domain) do
                create(:private_domain,
                       name: 'mtls.example.com',
                       owning_organization: org,
                       enforce_route_policies: true,
                       route_policies_scope: 'space')
              end
              let(:mtls_route) { create(:route, host: 'myapp', domain: enforce_domain, space: space) }
              let!(:app_policy) do
                create(:route_policy, source: "cf:app:#{valid_uuid}", route_id: mtls_route.id)
              end
              let!(:space_policy) do
                create(:route_policy, source: "cf:space:#{valid_uuid}", route_id: mtls_route.id)
              end

              before do
                create(:route_mapping_model, app: process.app, route: mtls_route, process_type: process.type)
              end

              it 'injects route_policy_scope and route_policy_sources into route options' do
                http_routes = ri['http_routes']
                mtls_entry = http_routes.find { |r| r['hostname'] == 'myapp.mtls.example.com' }

                expect(mtls_entry).not_to be_nil
                expect(mtls_entry['options']['route_policy_scope']).to eq('space')
                expect(mtls_entry['options']['route_policy_sources']).to include("cf:app:#{valid_uuid}")
                expect(mtls_entry['options']['route_policy_sources']).to include("cf:space:#{valid_uuid}")
              end

              it 'does not query service accounts for non-account sources' do
                expect { routing_info.routing_info }.to have_queried_db_times(/FROM .service_accounts./i, 0)
              end

              context 'when routes grant service account sources' do
                let(:second_route) { create(:route, host: 'other', domain: enforce_domain, space: space) }
                let(:accounts) do
                  space.organization.update(service_account_prefix: 'route-team')
                  %w[first-worker second-worker third-worker].map { |name| ServiceAccountModel.create(name: name, space: space) }
                end

                before do
                  create(:route_mapping_model, app: process.app, route: second_route, process_type: process.type)
                  accounts.each do |account|
                    [mtls_route, second_route].each { |route| create(:route_policy, source: "cf:svc:route-team:#{account.name}", route_id: route.id) }
                  end
                end

                it 'resolves every account source with one batched account query' do
                  info = nil
                  expect { info = routing_info.routing_info }.to have_queried_db_times(/FROM .service_accounts./i, 1)

                  sources = info['http_routes'].find { |r| r['hostname'] == 'other.mtls.example.com' }['options']['route_policy_sources'].split(',')
                  expect(sources).to match_array(accounts.map { |account| "cf:svc:route-team:#{account.name}" })
                end
              end

              context 'when the route has no route policies' do
                before do
                  app_policy.destroy
                  space_policy.destroy
                end

                it 'injects route_policy_scope but omits route_policy_sources key' do
                  http_routes = ri['http_routes']
                  mtls_entry = http_routes.find { |r| r['hostname'] == 'myapp.mtls.example.com' }

                  expect(mtls_entry['options']['route_policy_scope']).to eq('space')
                  expect(mtls_entry['options']).not_to have_key('route_policy_sources')
                end
              end
            end
          end

          context 'tcp routes' do
            let!(:domain) { create(:shared_domain, name: 'tcpdomain.com', router_group_guid: 'router-group-guid-1') }
            let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [9090]) }
            let(:tcp_route) { create(:route, domain: domain, space: space, port: 52_000) }

            context 'with only one app port mapped to route' do
              let!(:route_mapping) { create(:route_mapping_model, app: process.app, route: tcp_route, app_port: 9090) }

              it 'returns the app port in routing info' do
                expected_tcp = [
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route.port, 'container_port' => 9090 }
                ]

                expect(ri.keys).to match_array %w[tcp_routes internal_routes]
                expect(ri['tcp_routes']).to match_array expected_tcp
              end
            end

            context 'with multiple app ports Îmapped to same route' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [9090, 5555]) }
              let!(:route_mapping_1) { create(:route_mapping_model, app: process.app, route: tcp_route, app_port: 9090) }
              let!(:route_mapping_2) { create(:route_mapping_model, app: process.app, route: tcp_route, app_port: 5555) }

              it 'returns the app ports in routing info' do
                expected_tcp = [
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route.port, 'container_port' => 9090 },
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route.port, 'container_port' => 5555 }
                ]

                expect(ri.keys).to match_array %w[tcp_routes internal_routes]
                expect(ri['tcp_routes']).to match_array expected_tcp
              end
            end

            context 'with same app port mapped to different routes' do
              let(:tcp_route_1) { create(:route, domain: domain, space: space, port: 52_000) }
              let(:tcp_route_2) { create(:route, domain: domain, space: space, port: 52_001) }
              let!(:route_mapping_1) { create(:route_mapping_model, app: process.app, route: tcp_route_1, app_port: 9090) }
              let!(:route_mapping_2) { create(:route_mapping_model, app: process.app, route: tcp_route_2, app_port: 9090) }

              it 'returns the app ports in routing info' do
                expected_routes = [
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route_1.port, 'container_port' => 9090 },
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route_2.port, 'container_port' => 9090 }
                ]

                expect(ri.keys).to match_array %w[tcp_routes internal_routes]
                expect(ri['tcp_routes']).to match_array expected_routes
              end
            end

            context 'with different app ports mapped to different routes' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [9090, 5555]) }
              let(:tcp_route_1) { create(:route, domain: domain, space: space, port: 52_000) }
              let(:tcp_route_2) { create(:route, domain: domain, space: space, port: 52_001) }
              let!(:route_mapping_1) { create(:route_mapping_model, app: process.app, route: tcp_route_1, app_port: 9090) }
              let!(:route_mapping_2) { create(:route_mapping_model, app: process.app, route: tcp_route_2, app_port: 5555) }

              it 'returns the multiple route mappings in routing info' do
                expected_routes = [
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route_1.port, 'container_port' => 9090 },
                  { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route_2.port, 'container_port' => 5555 }
                ]

                expect(ri.keys).to match_array %w[tcp_routes internal_routes]
                expect(ri['tcp_routes']).to match_array expected_routes
              end
            end

            context 'with multiple route mappings to the same route with different apps' do
              let(:process) { ProcessModelFactory.make(space: space, diego: true) }
              let(:process2) { ProcessModelFactory.make(space: space, diego: true) }
              let!(:route_mapping1) { create(:route_mapping_model, app: process.app, route: tcp_route, app_port: 9090) }
              let!(:route_mapping2) { create(:route_mapping_model, app: process2.app, route: tcp_route, app_port: 9090) }

              it 'returns only one route without duplications' do
                expected_route = { 'router_group_guid' => domain.router_group_guid, 'external_port' => tcp_route.port, 'container_port' => 9090 }

                expect(ri.keys).to match_array %w[tcp_routes internal_routes]
                expect(ri['tcp_routes']).to contain_exactly expected_route
              end
            end
          end

          context 'internal routes' do
            let(:shared_internal_domain) { create(:shared_domain, name: 'apps.internal', internal: true) }

            let!(:internal_route) { create(:route, host: 'myroute', domain: shared_internal_domain) }

            before do
              create(:route_mapping_model, app: process.app, route: internal_route, process_type: process.type)
            end

            it 'returns multiple internal route hostnames' do
              expected_routes = [
                { 'hostname' => 'myroute.apps.internal' }
              ]

              expect(ri.keys).to contain_exactly('internal_routes')
              expect(ri['internal_routes']).to match_array expected_routes
            end

            it 'does not return internal route hostnames with the list of http routes' do
              expect(ri.keys).not_to include('http_routes')
            end
          end

          context 'with both http and tcp routes' do
            let(:process) { ProcessModelFactory.make(space: space, diego: true, ports: [8080, 9090, 5555]) }

            let(:http_domain) { create(:shared_domain, name: 'httpdomain.com', router_group_guid: router_group_guid_1) }
            let(:http_route) { create(:route, domain: domain, space: space, port: 8080) }

            let(:tcp_domain) { create(:shared_domain, name: 'tcpdomain.com', router_group_guid: router_group_guid_2) }
            let(:tcp_route) { create(:route, domain: tcp_domain, space: space, port: 52_000) }

            let!(:route_mapping_1) { create(:route_mapping_model, app: process.app, route: http_route, app_port: 8080) }
            let!(:route_mapping_2) { create(:route_mapping_model, app: process.app, route: http_route, app_port: 9090) }
            let!(:tcp_route_mapping) { create(:route_mapping_model, app: process.app, route: tcp_route, app_port: 5555) }

            let(:router_group_guid_1) { 'router-group-guid-1' }
            let(:router_group_guid_2) { 'router-group-guid-2' }
            let(:router_group_type_http) { 'http' }
            let(:router_group_type_tcp) { 'tcp' }
            let(:router_group_1) do
              VCAP::CloudController::RoutingApi::RouterGroup.new({
                                                                   'guid' => router_group_guid_1,
                                                                   'type' => router_group_type_http,
                                                                   'name' => 'router-group-1'
                                                                 })
            end
            let(:router_group_2) do
              VCAP::CloudController::RoutingApi::RouterGroup.new({
                                                                   'guid' => router_group_guid_2,
                                                                   'type' => router_group_type_tcp,
                                                                   'name' => 'router-group-1'
                                                                 })
            end

            before do
              allow(routing_api_client).to receive(:router_groups).and_return([router_group_1, router_group_2])
            end

            it 'returns the app port in routing info' do
              expected_tcp = [
                { 'router_group_guid' => tcp_domain.router_group_guid, 'external_port' => tcp_route.port, 'container_port' => 5555 }
              ]

              expect(ri.keys).to match_array %w[tcp_routes http_routes internal_routes]
              expect(ri['tcp_routes']).to match_array expected_tcp
              http_ports = ri['http_routes'].pluck('port')
              expect(http_ports).to contain_exactly(8080, 9090)
            end

            context 'errors in the routing_api_client' do
              it 'turns RoutingApiDisabled into an ApiError' do
                allow(routing_api_client).to receive(:router_group).and_raise(RoutingApi::RoutingApiDisabled)
                expect { ri }.to raise_error(CloudController::Errors::ApiError)
              end

              it 'turns RoutingApiUnavailable into an ApiError' do
                allow(routing_api_client).to receive(:router_group).and_raise(RoutingApi::RoutingApiUnavailable)
                expect { ri }.to raise_error(CloudController::Errors::ApiError)
              end

              it 'turns UaaUnavailable into an ApiError' do
                allow(routing_api_client).to receive(:router_group).and_raise(RoutingApi::UaaUnavailable)
                expect { ri }.to raise_error(CloudController::Errors::ApiError)
              end
            end
          end

          context 'when process disappeared' do
            before do
              process.destroy
            end

            it 'return an empty object' do
              expect(ri).to be_empty
            end
          end
        end
      end
    end
  end
end
