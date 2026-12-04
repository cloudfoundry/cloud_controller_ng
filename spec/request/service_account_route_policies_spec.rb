require 'spec_helper'

module VCAP::CloudController
  RSpec.describe 'Service account route sources' do
    it 'refuses a grant to an account whose deletion has begun' do
      org = create(:organization, service_account_prefix: 'route-team')
      space = create(:space, organization: org)
      ServiceAccountModel.create(name: 'route-worker', space: space, status: 'deleting', enabled: false)
      domain = create(:private_domain, owning_organization: org, enforce_route_policies: true)
      route = create(:route, space: space, domain: domain)
      body = { source: 'cf:svc:route-team:route-worker', relationships: { route: { data: { guid: route.guid } } } }
      post '/v3/route_policies', body.to_json, admin_headers_for(create(:user))
      expect(last_response.status).to eq(422)
    end

    it 'creates account rules without an extra router-version configuration' do
      org = create(:organization, service_account_prefix: 'route-team')
      space = create(:space, organization: org)
      ServiceAccountModel.create(name: 'route-worker', space: space)
      domain = create(:private_domain, owning_organization: org, enforce_route_policies: true)
      route = create(:route, space: space, domain: domain)
      body = { source: 'cf:svc:route-team:route-worker', relationships: { route: { data: { guid: route.guid } } } }
      post '/v3/route_policies', body.to_json, admin_headers_for(create(:user))
      expect(last_response.status).to eq(201)
      expect(parsed_response['source']).to eq(body[:source])
    end

    it 'rejects granting an unreadable account and filters qualified sources without parser failures' do
      org = create(:organization, service_account_prefix: 'route-team')
      space = create(:space, organization: org)
      hidden_space = create(:space, organization: create(:organization, service_account_prefix: 'hidden-team'))
      ServiceAccountModel.create(name: 'hidden-worker', space: hidden_space)
      domain = create(:private_domain, owning_organization: org, enforce_route_policies: true)
      route = create(:route, space: space, domain: domain)
      user = create(:user)
      headers = set_user_with_header_as_role(role: 'space_developer', org: org, space: space, user: user)
      body = { source: 'cf:svc:hidden-team:hidden-worker', relationships: { route: { data: { guid: route.guid } } } }
      post '/v3/route_policies', body.to_json, headers
      expect(last_response.status).to eq(422)
      get '/v3/route_policies?sources=cf:svc:route-team:missing-worker', nil, admin_headers_for(user)
      expect(last_response.status).to eq(200)
      expect(parsed_response['resources']).to eq([])
    end

    it 'resolves a qualified source to an immutable account reference and removes grants on deletion' do
      org = create(:organization, service_account_prefix: 'route-team')
      space = create(:space, organization: org)
      account = ServiceAccountModel.create(name: 'route-worker', space: space)
      domain = create(:private_domain, owning_organization: org, enforce_route_policies: true, route_policies_scope: 'space')
      route = create(:route, space: space, domain: domain)
      headers = admin_headers_for(create(:user))
      body = { source: 'cf:svc:route-team:route-worker', relationships: { route: { data: { guid: route.guid } } } }

      post '/v3/route_policies', body.to_json, headers

      expect(last_response.status).to eq(201)
      expect(parsed_response['source']).to eq(body[:source])
      policy = RoutePolicy.first(guid: parsed_response['guid'])
      expect(policy.source_guid).to eq(account.guid)
      get "/v3/route_policies/#{policy.guid}?include=source", nil, headers
      expect(parsed_response.dig('relationships', 'service_account', 'data', 'guid')).to eq(account.guid)
      expect(parsed_response.dig('included', 'service_accounts').pluck('guid')).to eq([account.guid])
      account.destroy
      expect(RoutePolicy.first(guid: policy.guid)).to be_nil
    end

    context 'when presenting several account sources' do
      let(:org) { create(:organization, service_account_prefix: 'route-team') }
      let(:space) { create(:space, organization: org) }
      let(:route) { create(:route, space: space, domain: create(:private_domain, owning_organization: org, enforce_route_policies: true)) }
      let(:headers) { admin_headers_for(create(:user)) }
      let!(:sources) do
        %w[first-worker second-worker third-worker].map do |name|
          ServiceAccountModel.create(name: name, space: space)
          create(:route_policy, route: route, source: "cf:svc:route-team:#{name}").source
        end
      end

      it 'lists policies with one batched account query' do
        expect { get '/v3/route_policies', nil, headers }.to have_queried_db_times(/FROM .service_accounts./i, 1)
        expect(last_response.status).to eq(200)
        expect(parsed_response['resources'].pluck('source')).to match_array(sources)
      end

      it 'includes route policies with one batched account query' do
        expect { get "/v3/routes/#{route.guid}?include=route_policies", nil, headers }.to have_queried_db_times(/FROM .service_accounts./i, 1)
        expect(last_response.status).to eq(200)
        expect(parsed_response.dig('included', 'route_policies').pluck('source')).to match_array(sources)
      end
    end

    context 'when account deletion removes route grants', isolation: :truncation do
      let(:org) { create(:organization, service_account_prefix: 'route-team') }
      let(:space) { create(:space, organization: org) }
      let!(:account) { ServiceAccountModel.create(name: 'route-worker', space: space) }
      let(:route) { create(:route, space: space, domain: create(:private_domain, owning_organization: org, enforce_route_policies: true)) }
      let!(:policy) { create(:route_policy, route: route, source: 'cf:svc:route-team:route-worker') }
      let(:notifications) { [] }

      before do
        allow_any_instance_of(RoutePolicy).to receive(:notify_diego) do |removed|
          notifications << [removed.guid, ServiceAccountModel.db.in_transaction?]
        end
      end

      it 'does not publish removals when the deletion rolls back' do
        ServiceAccountModel.db.transaction do
          ServiceAccountModel.db.transaction(savepoint: true) do
            account.destroy
            raise Sequel::Rollback
          end
        end

        expect(notifications).to be_empty
        expect(RoutePolicy.first(guid: policy.guid)).not_to be_nil
      end

      it 'publishes each removal once, after the deletion commits' do
        ServiceAccountModel.db.transaction do
          ServiceAccountModel.db.transaction(savepoint: true) { account.destroy }
          expect(notifications).to be_empty
        end

        expect(notifications).to eq([[policy.guid, false]])
        expect(RoutePolicy.first(guid: policy.guid)).to be_nil
      end
    end
  end
end
