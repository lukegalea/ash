# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

# Fixture resource/domain for the dialyzer conformance script
# (`scripts/dialyzer_interface_specs.exs`). Compiled at script-run time with
# `config :ash, :generate_interface_specs, true`, so the generated functions
# carry the generated @type/@spec.

defmodule DialyzerFixtures.Thing do
  use Ash.Resource,
    domain: DialyzerFixtures.Domain,
    data_layer: Ash.DataLayer.Ets,
    primary_read_warning?: false

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :kind, :atom do
      constraints one_of: [:widget, :gadget]
      public? true
    end

    attribute :count, :integer do
      public? true
    end
  end

  relationships do
    # the FK attribute (parent_id, :uuid) is synthesized by a DSL transformer;
    # the generated input type must still include it when accepted
    belongs_to :parent, DialyzerFixtures.Thing
  end

  actions do
    default_accept [:name, :kind, :count, :parent_id]
    defaults [:read, :destroy]

    create :create do
      argument :labels, {:array, :string}, default: []
    end

    update :bump do
      accept [:count]
    end

    destroy :trash do
      argument :reason, :string, allow_nil?: false
    end

    action :describe, :string do
      argument :name, :string, allow_nil?: false

      run fn input, _ ->
        {:ok, "thing: " <> input.arguments.name}
      end
    end
  end

  code_interface do
    define :create
    define :bump
    define :trash, args: [:reason]
    define :describe, args: [:name]
  end
end

defmodule DialyzerFixtures.Domain do
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource DialyzerFixtures.Thing do
      define :register_thing, action: :create
    end
  end
end
