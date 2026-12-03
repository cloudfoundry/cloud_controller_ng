module VCAP::CloudController
  class UsernamePopulator
    attr_reader :uaa_client

    def initialize(uaa_client)
      @uaa_client = uaa_client
    end

    def transform(users, _opts={})
      users = Array(users)
      client_ids = users.select(&:is_oauth_client).map(&:guid)
      # Only ready accounts have proven ownership of their managed client; other states may
      # share the identifier with an unrelated pre-existing client, so they use the UAA lookup.
      accounts = ServiceAccountModel.for_client_ids(client_ids).where(status: 'ready').all
      account_names = accounts.to_h { |account| [account.client_id, account.name] }
      users_for_uaa_lookup = users.reject { |user| user.is_oauth_client && account_names.key?(user.guid) }
      username_mapping = users_for_uaa_lookup.empty? ? {} : uaa_client.usernames_for_ids(users_for_uaa_lookup.collect(&:guid))
      users.each { |user| user.username = user.is_oauth_client && account_names.key?(user.guid) ? account_names[user.guid] : username_mapping[user.guid] }
    end
  end
end
