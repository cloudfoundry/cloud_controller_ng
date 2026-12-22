require 'spec_helper'

module VCAP::CloudController
  RSpec.describe IncludeOrganizationDecorator do
    subject(:decorator) { IncludeOrganizationDecorator }
    let(:organization1) { create(:organization, name: 'first-organization', created_at: Time.now.utc - 1.second) }
    let(:organization2) { create(:organization, name: 'second-organization') }

    let(:space1) { create(:space, name: 'first-space', organization: organization1) }
    let(:space2) { create(:space, name: 'second-space', organization: organization2) }

    let(:apps) { [create(:app_model, space: space1), create(:app_model, space: space2), create(:app_model, space: space1)] }

    before do
      set_current_user_as_admin
    end

    it 'decorates the given hash with organizations from apps in the correct order' do
      wreathless_hash = { foo: 'bar' }
      hash = subject.decorate(wreathless_hash, apps)
      expect(hash[:foo]).to eq('bar')
      expect(hash[:included][:organizations]).to eq([Presenters::V3::OrganizationPresenter.new(organization1).to_hash,
                                                     Presenters::V3::OrganizationPresenter.new(organization2).to_hash])
    end

    it 'does not overwrite other included fields' do
      wreathless_hash = { foo: 'bar', included: { monkeys: %w[zach greg] } }
      hash = subject.decorate(wreathless_hash, apps)
      expect(hash[:foo]).to eq('bar')
      expect(hash[:included][:organizations]).to contain_exactly(Presenters::V3::OrganizationPresenter.new(organization1).to_hash,
                                                                 Presenters::V3::OrganizationPresenter.new(organization2).to_hash)
      expect(hash[:included][:monkeys]).to match_array(%w[zach greg])
    end

    it 'only includes organizations the user can read' do
      set_current_user_as_role(role: 'space_developer', org: organization1, space: space1)

      hash = subject.decorate({}, apps)

      expect(hash[:included][:organizations].pluck(:guid)).to contain_exactly(organization1.guid)
    end

    it 'returns an empty list without querying organizations when there are no resources' do
      set_current_user_as_role(role: 'space_developer', org: organization1, space: space1)

      hash = nil
      expect { hash = subject.decorate({}, []) }.to have_queried_db_times(/organizations/i, 0)
      expect(hash[:included][:organizations]).to eq([])
    end

    describe '.match?' do
      it 'matches include arrays containing "org"' do
        expect(decorator.match?(%w[potato org turnip])).to be(true)
      end

      it 'matches include arrays containing "space.organization"' do
        expect(decorator.match?(['potato', 'space.organization', 'turnip'])).to be(true)
      end

      it 'does not match other include arrays' do
        expect(decorator.match?(%w[potato turnip])).not_to be(true)
      end
    end
  end
end
