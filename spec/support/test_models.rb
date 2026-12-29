module VCAP::CloudController
  class TestModelDestroyDep < Sequel::Model; end
  class TestModelNullifyDep < Sequel::Model; end
  class TestModelManyToOne < Sequel::Model
    many_to_one :test_model
    export_attributes :test_model_guid
  end
  class TestModelManyToMany < Sequel::Model
    one_to_many :test_model_second_levels
  end
  class TestModelSecondLevel < Sequel::Model
    many_to_one :test_model_many_to_many
  end

  class TestModel < Sequel::Model
    one_to_many :test_model_destroy_deps
    one_to_many :test_model_nullify_deps
    one_to_many :test_model_many_to_ones
    many_to_many :test_model_many_to_manies, join_table: :test_model_m_to_m_test_models

    add_association_dependencies(test_model_destroy_deps: :destroy,
                                 test_model_nullify_deps: :nullify)

    import_attributes :required_attr, :unique_value, :test_model_many_to_many_guids
    export_attributes :unique_value, :sortable_value, :nonsortable_value

    def validate
      validates_unique :unique_value
    end
  end

  class TestModelRedact < Sequel::Model
    import_attributes :redacted
    export_attributes :redacted
  end
end
