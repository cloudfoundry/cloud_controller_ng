require 'cloud_controller/rest_controller/routes'
require 'cloud_controller/basic_auth/basic_auth_authenticator'
require 'vcap/json_message'
require 'vcap/rest_api'

module VCAP::CloudController::RestController
  # The base class for all api endpoints.
  class BaseController
    include VCAP::CloudController
    include CloudController::Errors
    include VCAP::RestAPI
    include Routes
    extend Forwardable

    def_delegators :@sinatra, :redirect, :request

    # Create a new rest api endpoint.
    #
    # @param [Hash] config CC configuration
    #
    # @param [Steno::Logger] logger The logger to use during the request.
    #
    # @param [Hash] env The http environment for the request.
    #
    # @param [Hash] params The http query parms and/or the parameters in a
    # multipart post.
    #
    # @param [IO] body The request body.
    #
    # @param [Sinatra::Base] sinatra The sinatra object associated with the
    # request.
    #
    # We had been trying to keep everything relatively framework
    # agnostic in the base api and everthing build on it, but, the need to call
    # send_file changed that.
    #
    def initialize(config, logger, env, params, body, sinatra=nil, dependencies={})
      @config  = config
      @logger  = logger
      @env     = env
      @params  = params
      @body    = body
      @sinatra = sinatra

      @queryer = VCAP::CloudController::Permissions.new(VCAP::CloudController::SecurityContext.current_user)

      inject_dependencies(dependencies)
    end

    # Override this to set dependencies
    #
    def inject_dependencies(dependencies={}); end

    # Main entry point for the rest routes.  Acts as the final location
    # for catching any unhandled sequel and db exceptions.  By calling
    # translate_and_log_exception, they will get logged so that we can
    # address them and will get converted to a generic invalid request
    # so that they can be investigated and have more accurate error
    # reporting added.
    #
    # @param [Symbol] operation The method to dispatch to.
    #
    # @param [Array] args The arguments to the method being dispatched to.
    #
    # @return [Object] Returns an array of [http response code, Header hash,
    # body string], or just a body string.
    def dispatch(operation, *args)
      logger.debug 'cc.dispatch', endpoint: operation, args: args
      check_authentication(operation)
      check_arguments_encoding(args)
      send(operation, *args)
    rescue Sequel::ValidationFailed, Sequel::HookFailed => e
      raise CloudController::Errors::ApiError.new_from_details('InvalidRequest', e.message)
    rescue Sequel::DatabaseError => e
      raise self.class.translate_and_log_exception(logger, e)
    rescue CloudController::Blobstore::BlobstoreError => e
      raise CloudController::Errors::ApiError.new_from_details('BlobstoreError', e.message)
    rescue JsonMessage::Error => e
      logger.debug("Rescued JsonMessage::Error at #{__FILE__}:#{__LINE__}\n#{e.inspect}\n#{e.backtrace.join("\n")}")
      raise CloudController::Errors::ApiError.new_from_details('MessageParseError', e)
    rescue CloudController::Errors::InvalidRelation => e
      raise CloudController::Errors::ApiError.new_from_details('InvalidRelation', e)
    end

    # Fetch the current active user.  May be nil
    #
    # @return [User] User object for the currently active user
    def user
      VCAP::CloudController::SecurityContext.current_user
    end

    # Fetch the current roles in a Roles object.
    #
    # @return [Roles] Roles object that can be queried for roles
    def roles
      VCAP::CloudController::SecurityContext.roles
    end

    # see Sinatra::Base#send_file
    def send_file(path, opts={})
      @sinatra.send_file(path, opts)
    end

    def set_header(name, value)
      @sinatra.headers[name] = value
    end

    def add_warning(warning)
      escaped_warning = CGI.escape(warning)
      existing_warning = @sinatra.headers['X-Cf-Warnings']

      new_warning = existing_warning.nil? ? escaped_warning : "#{existing_warning},#{escaped_warning}"

      set_header('X-Cf-Warnings', new_warning)
    end

    def check_authentication(operation)
      # The logic here is a bit oddly ordered, but it supports the
      # legacy calls setting a user, but not providing a token.
      return if self.class.allow_unauthenticated_access?(operation)
      return if VCAP::CloudController::SecurityContext.current_user

      if VCAP::CloudController::SecurityContext.missing_token?
        raise CloudController::Errors::NotAuthenticated
      elsif VCAP::CloudController::SecurityContext.invalid_token?
        raise CloudController::Errors::InvalidAuthToken
      else
        logger.error 'Unexpected condition: valid token with no user/client id ' \
                     "or admin scope. Token hash: #{VCAP::CloudController::SecurityContext.token}"
        raise CloudController::Errors::InvalidAuthToken
      end
    end

    def check_arguments_encoding(args)
      args.each do |arg|
        if arg.respond_to?(:valid_encoding?) && !arg.valid_encoding?
          raise CloudController::Errors::ApiError.new_from_details('InvalidRequest',
                                                                   "Invalid encoding for parameter: #{arg}")
        end
      end
    end

    def check_read_permissions!
      return if SecurityContext.roles.admin? ||
                SecurityContext.roles.admin_read_only? ||
                SecurityContext.roles.global_auditor? ||
                SecurityContext.scopes.include?('cloud_controller.read')

      raise CloudController::Errors::ApiError.new_from_details('NotAuthorized')
    end

    def current_user
      SecurityContext.current_user
    end

    def current_user_email
      SecurityContext.current_user_email
    end

    attr_reader :config, :logger, :env, :params, :body, :queryer

    class << self
      include VCAP::CloudController

      def deprecated_endpoint(path, message='Endpoint deprecated')
        controller.after "#{path}*" do
          headers['X-Cf-Warnings'] ||= CGI.escape(message)
        end
      end

      def allow_unauthenticated_access(options={})
        if options[:only]
          @allow_unauthenticated_access_ops = Array(options[:only])
        else
          @allow_unauthenticated_access_to_all_ops = true
        end
      end

      def authenticate_basic_auth(path)
        controller.before path do
          credentials = yield

          raise CloudController::Errors::NotAuthenticated unless CloudController::BasicAuth::BasicAuthAuthenticator.valid?(env, credentials)
        end
      end

      def allow_unauthenticated_access?(operation)
        if @allow_unauthenticated_access_to_all_ops
          @allow_unauthenticated_access_to_all_ops
        elsif @allow_unauthenticated_access_ops
          @allow_unauthenticated_access_ops.include?(operation)
        end
      end

      def translate_and_log_exception(logger, e)
        msg = ["exception not translated: #{e.class} - #{e.message}"]
        msg[0] = msg[0] + ':'
        msg.concat(e.backtrace).join('\\n')
        logger.warn(msg.join('\\n'))
        CloudController::Errors::ApiError.new_from_details('DatabaseError')
      end
    end
  end
end
