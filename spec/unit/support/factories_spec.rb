require 'spec_helper'

RSpec.describe 'Factory sequences' do
  {
    name: :name,
    label: :label,
    token: :token,
    provider: :provider,
    port: :port,
    type: :type,
    description: :description,
    service_credentials: :service_credentials,
    uaa_id: :uaa_id,
    domain: :domain,
    host: :host,
    extra: :extra,
    instance_index: :instance_index,
    unique_id: :unique_id,
    error_message: :error_message,
    sequence_id: :sequence_id,
    stack_name: :stack
  }.each do |factory_sequence, sham_generator|
    context "when generating #{factory_sequence} through factories and Sham" do
      it 'shares a counter and generates distinct values in both orders' do
        expect(FactoryBot::Internal.sequence_by_name(factory_sequence)).to equal(
          FactoryBot::Internal.sequence_by_name(:"sham_#{sham_generator}")
        )

        values = [
          generate(factory_sequence),
          Sham.public_send(sham_generator),
          Sham.public_send(sham_generator),
          generate(factory_sequence)
        ]

        expect(values.uniq).to eq(values)
      end
    end
  end

  it 'advances the shared sequence when generating a Sham description after a factory description' do
    description = generate(:description)

    expect(Sham.description).to eq(description.succ)
    expect(generate(:description)).to eq(description.succ.succ)
  end

  it 'advances the shared sequence when generating a factory description after a Sham description' do
    description = Sham.description

    expect(generate(:description)).to eq(description.succ)
    expect(Sham.description).to eq(description.succ.succ)
  end
end
