require 'spec_helper'
require 'request_spec_shared_examples'

RSpec.describe 'Internal Log Access Endpoint' do
  let(:user) { create(:user) }
  let(:space) { create(:space) }
  let(:org) { space.organization }
  let(:app_model) { create(:app_model, space:) }

  describe 'GET /internal/v4/log_access/:app_guid' do
    context 'permissions' do
      let(:api_call) { ->(user_headers) { get "/internal/v4/log_access/#{app_model.guid}", nil, user_headers } }
      let(:expected_codes_and_responses) do
        h = Hash.new({ code: 200 }.freeze)
        %w[no_role org_auditor org_billing_manager].each { |r| h[r] = { code: 404 } }
        h
      end

      it_behaves_like 'permissions for single object endpoint', ALL_PERMISSIONS
    end

    context 'when the guid is for a process' do
      let(:process_model) { create(:process_model) }

      it 'returns 200' do
        get "/internal/v4/log_access/#{process_model.guid}", nil, admin_headers
        expect(last_response.status).to eq(200)
      end
    end
  end
end
