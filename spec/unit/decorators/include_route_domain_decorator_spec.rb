require 'spec_helper'
require 'decorators/include_route_domain_decorator'

module VCAP::CloudController
  RSpec.describe IncludeRouteDomainDecorator do
    subject(:decorator) { IncludeRouteDomainDecorator }
    let(:domain1) { create(:shared_domain, name: 'z-first-domain.example.com') }
    let(:domain2) { create(:shared_domain, name: 'a-second-domain.example.com') }
    let(:routes) { [create(:route, domain: domain1), create(:route, domain: domain2), create(:route, domain: domain1)] }

    before do
      set_current_user_as_admin
    end

    it 'decorates the given hash with domains from routes in asciibetical order' do
      undecorated_hash = { i_am: 'tim' }
      hash = subject.decorate(undecorated_hash, routes)
      expect(hash[:i_am]).to eq('tim')
      expect(hash[:included][:domains]).to eq([Presenters::V3::DomainPresenter.new(domain2).to_hash, Presenters::V3::DomainPresenter.new(domain1).to_hash])
    end

    it 'does not overwrite other included fields' do
      undecorated_hash = { foo: 'bar', included: { favorite_fruits: %w[tomato cucumber] } }
      hash = subject.decorate(undecorated_hash, routes)
      expect(hash[:foo]).to eq('bar')
      expect(hash[:included][:domains]).to contain_exactly(Presenters::V3::DomainPresenter.new(domain1).to_hash, Presenters::V3::DomainPresenter.new(domain2).to_hash)
      expect(hash[:included][:favorite_fruits]).to match_array(%w[tomato cucumber])
    end

    it 'only includes domains the user can read' do
      space = create(:space)
      owned_domain = create(:private_domain, owning_organization: space.organization)
      domain_shared_with_org = create(:private_domain)
      domain_shared_with_org.add_shared_organization(space.organization)
      unreadable_domain = create(:private_domain)
      routes = [domain1, owned_domain, domain_shared_with_org, unreadable_domain].map do |domain|
        create(:route, domain: domain, space: create(:space, organization: domain.owning_organization || space.organization))
      end
      set_current_user_as_role(role: 'space_developer', org: space.organization, space: space)

      hash = subject.decorate({}, routes)

      expect(hash[:included][:domains].pluck(:guid)).to contain_exactly(domain1.guid, owned_domain.guid, domain_shared_with_org.guid)
    end

    it 'returns an empty list without querying domains when there are no routes' do
      space = create(:space)
      set_current_user_as_role(role: 'space_developer', org: space.organization, space: space)

      hash = nil
      expect { hash = subject.decorate({}, []) }.to have_queried_db_times(/domains/i, 0)
      expect(hash[:included][:domains]).to eq([])
    end

    describe '.match?' do
      it 'matches include arrays containing "domain"' do
        expect(decorator.match?(%w[potato domain turnip])).to be(true)
      end

      it 'does not match other include arrays' do
        expect(decorator.match?(%w[vegetal turnip])).not_to be(true)
      end
    end
  end
end
