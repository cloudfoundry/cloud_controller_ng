require 'controllers/base/front_controller'

module VCAP::CloudController::RestController
  module Routes
    def self.included(base)
      base.extend(ClassMethods)
    end

    module ClassMethods
      def define_route(verb, path, method=nil, &blk)
        opts = {}
        klass = self
        controller.send(verb, path, opts) do |*args|
          logger.debug "dispatch #{klass} #{verb} #{path}"
          controller_factory = CloudController::ControllerFactory.new(@config, logger, env, request.params, request.body, self)
          api = controller_factory.create_controller(klass)
          if method
            api.dispatch(method, *args)
          else
            blk.yield(api, *args)
          end
        end
      end

      %i[post get put delete patch].each do |verb|
        define_method(verb) do |*args, &blk|
          (path, method) = *args
          define_route(verb, path, method, &blk)
        end
      end

      private

      def controller
        VCAP::CloudController::FrontController
      end
    end
  end
end
