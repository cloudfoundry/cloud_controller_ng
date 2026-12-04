require 'spec_helper'
require 'decorators/include_route_policy_source_decorator'

module VCAP::CloudController
  RSpec.describe IncludeRoutePolicySourceDecorator do
    subject(:decorator) { IncludeRoutePolicySourceDecorator }

    let(:domain) { create(:shared_domain, name: 'apps.identity', enforce_route_policies: true) }
    let(:space) { create(:space) }
    let(:route) { create(:route, space:, domain:) }

    before do
      allow(Permissions).to receive(:new).and_return(instance_double(Permissions, can_read_globally?: true))
    end

    describe '.match?' do
      it 'matches when include params contain "source"' do
        expect(decorator.match?(['source'])).to be true
      end

      it 'does not match when include params do not contain "source"' do
        expect(decorator.match?(['route'])).to be false
      end

      it 'does not match nil' do
        expect(decorator.match?(nil)).not_to be(true)
      end
    end

    describe '.decorate' do
      let(:app1) { create(:app_model, space:) }
      let(:space1) { create(:space) }
      let(:org1) { space1.organization }
      let(:policy_app) { create(:route_policy, source: "cf:app:#{app1.guid}", route_id: route.id) }
      let(:policy_space) { create(:route_policy, source: "cf:space:#{space1.guid}", route_id: route.id) }
      let(:policy_org) { create(:route_policy, source: "cf:org:#{org1.guid}", route_id: route.id) }
      let(:policy_any) { create(:route_policy, source: 'cf:any', route_id: route.id) }

      it 'includes apps, spaces, and orgs from policy sources' do
        hash = decorator.decorate({}, [policy_app, policy_space, policy_org])
        expect(hash[:included][:apps].pluck(:guid)).to contain_exactly(app1.guid)
        expect(hash[:included][:spaces].pluck(:guid)).to contain_exactly(space1.guid)
        expect(hash[:included][:organizations].pluck(:guid)).to contain_exactly(org1.guid)
      end

      it 'omits cf:any sources (no resource to include)' do
        hash = decorator.decorate({}, [policy_any])
        expect(hash[:included][:apps]).to be_empty
        expect(hash[:included][:spaces]).to be_empty
        expect(hash[:included][:organizations]).to be_empty
      end

      it 'does not overwrite other included fields' do
        hash = decorator.decorate({ included: { monkeys: ['zach'] } }, [policy_any])
        expect(hash[:included][:monkeys]).to eq(['zach'])
      end

      context 'when the user cannot read certain source resources' do
        let(:other_space) { create(:space) }
        let(:other_org) { other_space.organization }
        let(:other_app) { create(:app_model, space: other_space) }

        let(:policy_readable_app) { create(:route_policy, source: "cf:app:#{app1.guid}", route_id: route.id) }
        let(:policy_unreadable_app) { create(:route_policy, source: "cf:app:#{other_app.guid}", route_id: route.id) }
        let(:policy_readable_space) { create(:route_policy, source: "cf:space:#{space1.guid}", route_id: route.id) }
        let(:policy_unreadable_space) { create(:route_policy, source: "cf:space:#{other_space.guid}", route_id: route.id) }
        let(:policy_readable_org) { create(:route_policy, source: "cf:org:#{org1.guid}", route_id: route.id) }
        let(:policy_unreadable_org) { create(:route_policy, source: "cf:org:#{other_org.guid}", route_id: route.id) }

        let(:permission_queryer) do
          instance_double(
            Permissions,
            can_read_globally?: false,
            readable_space_guids_query: Space.where(id: [space.id, space1.id]).select(:guid),
            readable_org_guids_query: Organization.where(id: org1.id).select(:guid)
          )
        end

        before do
          allow(Permissions).to receive(:new).and_return(permission_queryer)
        end

        it 'excludes apps the user cannot read' do
          hash = decorator.decorate({}, [policy_readable_app, policy_unreadable_app])
          app_guids = hash[:included][:apps].pluck(:guid)
          expect(app_guids).to include(app1.guid)
          expect(app_guids).not_to include(other_app.guid)
        end

        it 'excludes spaces the user cannot read' do
          hash = decorator.decorate({}, [policy_readable_space, policy_unreadable_space])
          space_guids = hash[:included][:spaces].pluck(:guid)
          expect(space_guids).to include(space1.guid)
          expect(space_guids).not_to include(other_space.guid)
        end

        it 'excludes organizations the user cannot read' do
          hash = decorator.decorate({}, [policy_readable_org, policy_unreadable_org])
          org_guids = hash[:included][:organizations].pluck(:guid)
          expect(org_guids).to include(org1.guid)
          expect(org_guids).not_to include(other_org.guid)
        end
      end

      context 'with service account sources' do
        let(:org) { create(:organization, service_account_prefix: 'route-team') }
        let(:user) { create(:user) }
        let(:readable_spaces) { Array.new(3) { create(:space, organization: org) } }
        let(:unreadable_space) { create(:space, organization: org) }

        def account_policy(name, space)
          ServiceAccountModel.create(name: name, space: space)
          create(:route_policy, source: "cf:svc:route-team:#{name}", route_id: route.id)
        end

        def decorated_account_guids(policies)
          decorator.decorate({}, policies)[:included][:service_accounts].pluck(:guid)
        end

        def queries_during
          stub = allow(Sequel::Model.db).to receive(:_execute)
          stub.and_call_original
          calls = stub.and_record_arguments
          yield
          calls.size
        ensure
          allow(Sequel::Model.db).to receive(:_execute).and_call_original
        end

        before do
          allow(Permissions).to receive(:new).and_call_original
          org.add_user(user)
          readable_spaces.each { |space| space.add_developer(user) }
          SecurityContext.set(user, { 'scope' => [] })
        end

        it 'includes accounts entitled to readable spaces and excludes the rest' do
          readable = account_policy('readable-worker', readable_spaces.first)
          hidden = account_policy('hidden-worker', unreadable_space)

          expect(decorated_account_guids([readable, hidden])).to eq([readable.source_guid])
        end

        it 'includes zero-entitlement accounts for managers of the owning organization' do
          policy = account_policy('managed-worker', unreadable_space)
          ServiceAccountModel.first(guid: policy.source_guid).remove_all_entitled_spaces
          org.add_manager(user)

          expect(decorated_account_guids([policy])).to eq([policy.source_guid])
        end

        it 'resolves readability and presentation with a constant number of queries' do
          one = [account_policy('worker-0', readable_spaces[0])]
          many = one + [account_policy('worker-1', readable_spaces[1]), account_policy('worker-2', readable_spaces[2])]

          single = queries_during { decorator.decorate({}, one) }
          expect(queries_during { decorator.decorate({}, many) }).to eq(single)
          expect(decorated_account_guids(many)).to match_array(many.map(&:source_guid))
        end
      end
    end
  end
end
