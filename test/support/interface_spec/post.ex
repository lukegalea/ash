# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Post do
  @moduledoc """
  Fixture resource exercising every code-interface shape for spec generation:

  * create with accepted attributes (required and optional), a map argument and
    a positional argument
  * a `get?` read with a positional argument
  * a list read with pagination-friendly defaults
  * update with the record subject (default `require_reference?`)
  * update via `get_by` (subject resolved without a record — bulk path)
  * destroy with a record subject
  * a generic action with a declared `returns`
  * a calculation interface with a positional argument
  * custom inputs on an interface
  * a namespaced interface module
  """
  use Ash.Resource,
    domain: Ash.Test.InterfaceSpec.Domain,
    data_layer: Ash.DataLayer.Ets,
    primary_read_warning?: false

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id

    attribute :title, :string do
      allow_nil? false
      public? true
    end

    attribute :status, Ash.Test.InterfaceSpec.Status do
      default :draft
      public? true
    end

    attribute :score, :integer do
      public? true
    end

    timestamps()
  end

  actions do
    default_accept [:title, :status, :score]
    defaults [:read, :destroy]

    create :create do
      argument :bonus, :integer, allow_nil?: false
      argument :tags, {:array, :string}, allow_nil?: true, default: []
    end

    read :by_title do
      get? true

      argument :title, :string, allow_nil?: false
    end

    update :publish do
      accept [:status]
    end

    update :rename do
      accept []
    end

    destroy :purge do
      argument :reason, :string, allow_nil?: false
    end

    action :shout, :string do
      argument :name, :string, allow_nil?: false

      run fn input, _ ->
        {:ok, String.upcase(input.arguments.name)}
      end
    end
  end

  code_interface do
    define :create, args: [:bonus]
    define :create_via_namespace, action: :create, args: [:bonus], namespace: Posts
    define :by_title, get?: true
    define :publish
    define :rename, get_by: [:title]
    define :purge, args: [:reason]
    define :shout, args: [:name]

    define :create_with_greeting do
      action :create
      args [:bonus]

      custom_input :greeting, :string do
        allow_nil? false
      end
    end

    define_calculation :title_with_status, args: [:title]
  end

  calculations do
    calculate :title_with_status, :string, expr(title <> "-" <> status)
  end
end
