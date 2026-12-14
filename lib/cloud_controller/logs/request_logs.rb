require 'ipaddr'
require 'mixins/client_ip'

module VCAP::CloudController
  module Logs
    class RequestLogs
      include CloudFoundry::Middleware::ClientIp

      def initialize(logger)
        @incomplete_requests = {}
        @logger = logger
      end

      def start_request(request_id, env)
        request = ActionDispatch::Request.new(env)
        return if health_endpoint?(request)

        @logger.info(
          sprintf('Started %<method>s "%<path>s" for user: %<user>s, ip: %<ip>s with vcap-request-id: %<request_id>s at %<at>s',
                  method: request.request_method,
                  path: request.filtered_path,
                  user: env['cf.user_guid'],
                  ip: anonymize_ip(client_ip(request)),
                  request_id: request_id,
                  at: Time.now.utc),
          { request_method: request.request_method,
            request_fullpath: request.filtered_path }
        )
        @incomplete_requests.store(request_id, env)
      end

      def complete_request(request_id, status, env, time_taken_ms, total_db_query_time_us=nil, db_query_count=nil)
        return if @incomplete_requests.delete(request_id).nil?

        request = ActionDispatch::Request.new(env)

        log_fields = {
          status_code: status,
          time_taken_in_ms: time_taken_ms,
          request_method: request.request_method,
          request_fullpath: request.filtered_path
        }
        log_fields[:total_db_query_time_in_ms] = (total_db_query_time_us.to_f / 1_000) unless total_db_query_time_us.nil?
        log_fields[:db_query_count] = db_query_count unless db_query_count.nil?

        @logger.info("Completed #{status} vcap-request-id: #{request_id}", log_fields)
      end

      def log_incomplete_requests
        @incomplete_requests.each do |request_id, env|
          request = ActionDispatch::Request.new(env)

          @logger.error(
            sprintf('Incomplete request: %<method>s "%<path>s" for user: %<user>s, ip: %<ip>s with vcap-request-id: %<request_id>s',
                    method: request.request_method,
                    path: request.filtered_path,
                    user: env['cf.user_guid'],
                    ip: anonymize_ip(client_ip(request)),
                    request_id: request_id),
            { request_method: request.request_method,
              request_fullpath: request.filtered_path }
          )
        end
      end

      private

      def health_endpoint?(request)
        request.fullpath.match(%r{\A/healthz})
      end

      def anonymize_ip(request_ip)
        # Remove last octet of ip if EU GDPR compliance is needed
        ip = begin
          IPAddr.new(request_ip)
        rescue StandardError
          nil
        end
        if VCAP::CloudController::Config.config&.get(:logging, :anonymize_ips) && ip.nil?.!
          if ip.ipv4?
            ip.to_string.split('.')[0...-1].join('.') + '.0'
          else
            ip.to_string.split(':')[0...-5].join(':') + ':0000:0000:0000:0000:0000'
          end
        else
          begin
            ip.to_string
          rescue StandardError
            request_ip
          end
        end
      end
    end
  end
end
