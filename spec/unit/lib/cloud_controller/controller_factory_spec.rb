require 'spec_helper'

module CloudController
  RSpec.describe ControllerFactory do
    describe '#create_controller' do
      before do
        config = VCAP::CloudController::Config.config
        logger = double(:logger).as_null_object
        env = {}
        params = {}
        body = ''
        sinatra = nil

        @controller_factory = ControllerFactory.new(config, logger, env, params, body, sinatra)
        @dependency_locator = DependencyLocator.instance
      end

      it 'instantiates a controller without dependencies' do
        controller = @controller_factory.create_controller(VCAP::CloudController::InfoController)
        expect(controller).to be_instance_of(VCAP::CloudController::InfoController)
      end

      it 'instantiates a controller with dependencies' do
        controller = @controller_factory.create_controller(VCAP::CloudController::AppsSSHController)
        expect(controller).to be_instance_of(VCAP::CloudController::AppsSSHController)
      end
    end
  end
end
