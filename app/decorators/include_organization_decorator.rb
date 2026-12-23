module VCAP::CloudController
  class IncludeOrganizationDecorator
    class << self
      def match?(include)
        include&.intersect?(%w[org space.organization])
      end

      def decorate(hash, resources)
        hash[:included] ||= {}
        organization_ids = resources.map { |r| r.space.organization_id }.uniq
        if organization_ids.empty?
          hash[:included][:organizations] = []
          return hash
        end

        organizations_query = Organization.where(id: organization_ids).order(:created_at, :guid).
                              eager(Presenters::V3::OrganizationPresenter.associated_resources)
        organizations_query = with_readable_org_ids(organizations_query)

        hash[:included][:organizations] = organizations_query.all.map { |organization| Presenters::V3::OrganizationPresenter.new(organization).to_hash }
        hash
      end

      private

      # This method is used to filter out organizations that the user does not have read access to.
      # A route can be shared into a space of another org, whose users cannot read the org that owns the route.
      def with_readable_org_ids(organizations_query)
        permission_queryer = Permissions.new(SecurityContext.current_user)
        return organizations_query if permission_queryer.can_read_globally?

        organizations_query.where(id: permission_queryer.readable_org_ids_query)
      end
    end
  end
end
