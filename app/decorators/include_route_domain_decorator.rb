require 'fetchers/domain_fetcher'

module VCAP::CloudController
  class IncludeRouteDomainDecorator
    class << self
      def match?(include)
        include&.intersect?(%w[domain])
      end

      def decorate(hash, routes)
        hash[:included] ||= {}
        domain_ids = routes.map(&:domain_id).uniq
        if domain_ids.empty?
          hash[:included][:domains] = []
          return hash
        end

        domains_query = Domain.where(id: domain_ids).order(:name).
                        eager(Presenters::V3::DomainPresenter.associated_resources)
        domains_query = with_readable_domains(domains_query)

        hash[:included][:domains] = domains_query.all.map { |domain| Presenters::V3::DomainPresenter.new(domain).to_hash }
        hash
      end

      private

      # This method is used to filter out domains that the user does not have read access to.
      # A route on a private domain can be shared into a space of an org that cannot use that domain.
      def with_readable_domains(domains_query)
        permission_queryer = Permissions.new(SecurityContext.current_user)
        return domains_query if permission_queryer.can_read_globally?

        readable_domains = DomainFetcher.fetch_all_for_orgs(permission_queryer.readable_org_ids_for_domains_query)
        domains_query.where(id: readable_domains.select(:id))
      end
    end
  end
end
