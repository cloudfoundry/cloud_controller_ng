require 'factory_bot'

FactoryBot.definition_file_paths = [File.expand_path('factory_definitions', __dir__)]

FactoryBot.define do
  to_create do |instance|
    instance.save
    instance.refresh
  end

  # Aliases keep equivalent factory and legacy Sham generators on one counter.
  sequence(:email)                                                     { |n| "user-#{n}@example.com" }
  sequence(:name, aliases: [:sham_name])                               { |n| "name-#{n}" }
  sequence(:label, aliases: [:sham_label])                             { |n| "label-#{n}" }
  sequence(:token, aliases: [:sham_token])                             { |n| "token-#{n}" }
  sequence(:auth_username)                                             { |n| "auth-username-#{n}" }
  sequence(:auth_password)                                             { |n| "auth-password-#{n}" }
  sequence(:provider, aliases: [:sham_provider])                       { |n| "provider-#{n}" }
  sequence(:port, aliases: [:sham_port])                               { |n| n + 1000 }
  sequence(:url)                                                       { |n| "https://example.com/#{n}" }
  sequence(:type, aliases: [:sham_type])                               { |n| "type-#{n}" }
  sequence(:description, aliases: [:sham_description])                 { |n| "desc-#{n}" }
  sequence(:long_description)                                          { |n| "long-description-#{n}" }
  sequence(:version)                                                   { |n| "1.0.#{n}" }
  sequence(:service_credentials, aliases: [:sham_service_credentials]) { |n| { "creds-key-#{n}" => "creds-val-#{n}" } }
  sequence(:uaa_id, aliases: [:sham_uaa_id])                           { |n| "uaa-id-#{n}" }
  sequence(:domain, aliases: [:sham_domain])                           { |n| "domain-#{n}.example.com" }
  sequence(:host, aliases: [:sham_host])                               { |n| "host-#{n}" }
  sequence(:guid)                                                      { |_n| SecureRandom.uuid.to_s }
  sequence(:extra, aliases: [:sham_extra])                             { |n| "extra-#{n}" }
  sequence(:instance_index, aliases: [:sham_instance_index])           { |n| n }
  sequence(:unique_id, aliases: [:sham_unique_id])                     { |n| "unique-id-#{n}" }
  sequence(:status)                                                    { |_n| 'active' }
  sequence(:error_message, aliases: [:sham_error_message])             { |n| "error-message-#{n}" }
  sequence(:sequence_id, aliases: [:sham_sequence_id])                 { |n| n }
  sequence(:stack_name, aliases: [:sham_stack])                        { |n| "cflinuxfs-#{n}" }
  sequence(:feature_flag_name) do |n|
    flags = VCAP::CloudController::FeatureFlag::DEFAULT_FLAGS.keys.map(&:to_s)
    flags[(n - 1) % flags.size]
  end

  # Legacy Sham generators with distinct formats or random values.
  sequence(:sham_email)            { |n| "email-#{n}@somedomain.com" }
  sequence(:sham_auth_username)    { |n| "auth_username-#{n}" }
  sequence(:sham_auth_password)    { |n| "auth_password-#{n}" }
  sequence(:sham_url)              { |n| "https://foo.com/url-#{n}" }
  sequence(:sham_long_description) { |n| "long description-#{n} over 255 characters #{'-' * 255}" }
  sequence(:sham_version)          { |n| "version-#{n}" }
  sequence(:sham_guid)             { |_n| SecureRandom.uuid.to_s }
  sequence(:sham_status)           { |_n| %w[active suspended canceled].sample(1).first }
end

FactoryBot.find_definitions

RSpec.configure do |config|
  config.include FactoryBot::Syntax::Methods
end
