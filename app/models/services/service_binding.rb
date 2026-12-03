require 'models/helpers/process_types'
require 'models/runtime/helpers/service_operation_mixin'

module VCAP::CloudController
  class ServiceBinding < Sequel::Model
    include Serializer
    include ServiceOperationMixin

    plugin :after_initialize

    one_to_one :service_binding_operation

    one_to_many :labels, class: 'VCAP::CloudController::ServiceBindingLabelModel', key: :resource_guid, primary_key: :guid
    one_to_many :annotations, class: 'VCAP::CloudController::ServiceBindingAnnotationModel', key: :resource_guid, primary_key: :guid
    add_association_dependencies labels: :destroy
    add_association_dependencies annotations: :destroy

    many_to_one :app, class: 'VCAP::CloudController::AppModel', key: :app_guid, primary_key: :guid, without_guid_generation: true
    many_to_one :service_instance, key: :service_instance_guid, primary_key: :guid, without_guid_generation: true

    one_through_one :v2_app,
                    class: 'VCAP::CloudController::ProcessModel',
                    join_table: AppModel.table_name,
                    left_primary_key: :app_guid, left_key: :guid,
                    right_primary_key: :app_guid, right_key: :guid,
                    conditions: { type: ProcessTypes::WEB }

    set_field_as_encrypted :credentials
    serializes_via_json :credentials

    set_field_as_encrypted :volume_mounts, salt: :volume_mounts_salt
    serializes_via_json :volume_mounts

    import_attributes :app_guid, :service_instance_guid, :credentials, :syslog_drain_url, :name

    delegate :service, :service_plan, to: :service_instance

    def validate
      validates_presence :app
      validates_presence :service_instance
      validates_presence :type

      validate_space_match
      validate_cannot_change_binding

      validates_max_length 65_535, :volume_mounts if volume_mounts.present?
      validates_max_length 10_000, :syslog_drain_url, allow_nil: true
      validates_max_length 255, :name, allow_nil: true, message: Sequel.lit('The binding name is invalid. App binding names must be less than 256 characters.')

      validates_format(/\A(\w|-)+\z/, :name, message: Sequel.lit('The binding name is invalid. Valid characters are alphanumeric, underscore, and dash.')) if name.present?

      errors.add(:app, :invalid_relation) unless app.is_a?(AppModel)
    end

    def validate_space_match
      return unless service_instance && app
      return if service_instance.space == app.space

      return unless service_instance.shared_spaces.exclude?(app.space)

      errors.add(:service_instance, :space_mismatch)
    end

    def validate_cannot_change_binding
      return if new?

      app_change = column_change(:app_guid)
      errors.add(:app, :invalid_relation) if app_change && app_change[0] != app_change[1]

      service_change = column_change(:service_instance_guid)
      errors.add(:service_instance, :invalid_relation) if service_change && service_change[0] != service_change[1]
    end

    def to_hash(_opts={})
      { guid: }
    end

    def in_suspended_or_deleting_org?
      space&.in_suspended_or_deleting_org? || false
    end

    def in_suspended_or_deleting_space?
      space&.in_suspended_or_deleting_space? || false
    end

    delegate :space, to: :app

    delegate :name, to: :service_instance, prefix: true

    def after_initialize
      super
      self.guid ||= SecureRandom.uuid
    end

    def before_update
      encode_syslog_drain_url_commas
      super
    end

    def before_create
      # Runs inside the save transaction, so locks taken here are held until the binding is persisted.
      if @service_account_identity_captured
        verify_service_account_identity!
      else
        capture_service_account_identity!
      end
      encode_syslog_drain_url_commas
      super
    end

    # Snapshots the app's account identity for managed bindings. Apps without an assigned
    # account take no locks; a binding without identity remains valid if one is assigned later.
    def capture_service_account_identity!
      if app && service_instance.is_a?(ManagedServiceInstance) && app.service_account_guid
        db.transaction(savepoint: true) { self.service_account_guid = lock_entitled_service_account&.guid }
      end
      @service_account_identity_captured = true
    end

    # Rechecks a snapshot captured before an unlocked broker request; callers persist the binding in the same transaction.
    def verify_service_account_identity!
      return unless service_account_guid

      current = lock_entitled_service_account
      return if current&.guid == service_account_guid

      errors.add(:service_account, 'must match the app service account captured before the broker request')
      raise validation_failed_error
    end

    def lock_entitled_service_account
      app.lock!
      account = app.service_account
      account&.lock!
      if account && !(account.organization_id == app.space.organization_id &&
          account.db[:service_account_space_entitlements].where(service_account_guid: account.guid, space_guid: app.space_guid).for_update.first)
        errors.add(:service_account, 'must be entitled to the app space')
        raise validation_failed_error
      end
      account
    end

    private :verify_service_account_identity!, :lock_entitled_service_account

    def encode_syslog_drain_url_commas
      return unless syslog_drain_url

      self.syslog_drain_url = syslog_drain_url.gsub(',', '%2c')
    end

    def self.user_visibility_filter(user)
      { app: AppModel.user_visible(user) }
    end

    def last_operation
      service_binding_operation
    end

    def save_with_attributes_and_new_operation(attributes, operation)
      save_with_new_operation(operation, attributes:)
      self
    end

    def save_with_new_operation(last_operation, attributes: {})
      ServiceBinding.db.transaction do
        lock!
        set(attributes.except(:parameters, :route_services_url, :endpoints))
        save_changes

        self.last_operation.destroy if self.last_operation

        # it is important to create the service binding operation with the service binding
        # instead of doing self.service_binding_operation = x
        # because mysql will deadlock when requests happen concurrently otherwise.
        ServiceBindingOperation.create(last_operation.merge(service_binding_id: id))
        service_binding_operation(reload: true)
      end
    end

    dataset_module ServiceOperationDatasetMixin

    dataset_module do
      def last_operation_association
        :service_binding_operation
      end

      # 'active' means latest in state 'create succeeded' (or without any operation)
      def active_per_instance
        create_succeeded.
          from_self.
          select_append do
            row_number.function.over(
              partition: :service_instance_guid,
              order: [Sequel.desc(:created_at), Sequel.desc(:id)]
            ).as(:_rn)
          end.
          from_self.where(_rn: 1).
          order_by(:id)
      end
    end
  end
end
