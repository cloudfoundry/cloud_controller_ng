require 'spec_helper'

##
# While playing #156054638, we discovered that we were unable to remove these
# outdated endpoints. Some legacy LRPs will have these endpoints cached. When
# the LRPs try to restart, such as during a CF upgrade, they will be
# unable to download their assets and will crash unexpectedly.
#
RSpec.describe 'StagingsController download endpoint exists:' do
  describe 'GET /staging/v3/droplets/:guid/download' do
    let(:droplet) { create(:droplet_model) }

    context 'when an lrp tries to download a droplet' do
      it 'does not return a 404 because the endpoint is still present, or redirect to another endpoint with different auth' do
        get "/staging/v3/droplets/#{droplet.guid}/download", nil, {}
        expect(last_response.status).not_to eq(404)
        expect(last_response.status).not_to be_between(301, 308)
      end
    end
  end
end
