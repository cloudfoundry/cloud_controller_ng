require 'spec_helper'
require 'tempfile'

RSpec.describe 'Cloud controller Loggregator Integration', type: :integration do
  before(:all) do
    @authed_headers = {
      'Authorization' => "bearer #{admin_token}",
      'Accept' => 'application/json',
      'Content-Type' => 'application/json'
    }

    base_cc_config_file = 'config/cloud_controller.yml'
    port_8181_overrides = 'spec/fixtures/config/port_8181_config.yml'
    config = VCAP::CloudController::YAMLConfig.safe_load_file(base_cc_config_file).deep_merge(
      VCAP::CloudController::YAMLConfig.safe_load_file(port_8181_overrides)
    )
    config['loggregator'] = { 'endpoint' => 'localhost:12345' }

    @cc_config_file = Tempfile.new('cc_config.yml')
    @cc_config_file.write(YAML.dump(config))
    @cc_config_file.close

    start_cc(debug: false, config: @cc_config_file.path)

    @loggregator_server = FakeLoggregatorServer.new(12_345)
    @loggregator_server.start

    org = make_post_request('/v3/organizations',
                            { 'name' => "foo_org-#{SecureRandom.uuid}" }.to_json,
                            @authed_headers)
    org_guid = org.json_body['guid']

    space = make_post_request('/v3/spaces',
                              {
                                'name' => 'foo_space',
                                'relationships' => { 'organization' => { 'data' => { 'guid' => org_guid } } }
                              }.to_json,
                              @authed_headers)
    @space_guid = space.json_body['guid']
  end

  after(:all) do
    stop_cc
    @cc_config_file.unlink
    @loggregator_server.stop
  end

  it 'sends logs to the loggregator' do
    app = make_post_request('/v3/apps',
                            {
                              'name' => 'foo_app',
                              'relationships' => { 'space' => { 'data' => { 'guid' => @space_guid } } }
                            }.to_json,
                            @authed_headers)

    app_id = app.json_body['guid']
    messages = @loggregator_server.messages

    # v3 app creation also creates (and logs) the web process
    expect(messages.map { |m| m.log.payload }).to contain_exactly('Added process: "web"', "Created app with guid #{app_id}")

    message = messages.find { |m| m.log.payload.start_with?('Created app') }
    expect(message.source_id).to eq(app_id)
    expect(message.log.type).to eq(:OUT)
    expect(message.log.payload).to eq("Created app with guid #{app_id}")
    expect(message.tags['source_type']).to eq('API')
  end
end
