# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.Project do
  @moduledoc """
  The semantic manifest's exercise resource: attributes, actions, action
  arguments, policies (including a bypass and an expression check), and code
  interfaces — every v0 symbol kind except `aggregate`, which is covered by
  the app-scoped fixtures (`Ash.Test.Manifest.Todo`).
  """
  use Ash.Resource,
    domain: Ash.Test.SemanticManifest.Domain,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer],
    primary_read_warning?: false

  ets do
    private? true
  end

  policies do
    bypass actor_attribute_equals(:admin?, true) do
      authorize_if always()
      description "admins see everything"
    end

    policy action_type(:create) do
      description "creating requires an actor"
      authorize_if actor_present()
    end

    policy action_type(:read) do
      authorize_if expr(owner_id == ^actor(:id))
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :status, Ash.Test.SemanticManifest.Types.Status do
      default :draft
      public? true
    end

    attribute :priority, :atom do
      constraints one_of: [:low, :high]
      default :low
      public? true
    end

    attribute :external_id, :uuid do
      public? true
    end

    attribute :tags, {:array, :string} do
      default []
      public? true
    end
  end

  relationships do
    belongs_to :owner, Ash.Test.SemanticManifest.Owner do
      allow_nil? false
      public? true
    end
  end

  aggregates do
    exists :has_owner, :owner do
      public? true
    end
  end

  calculations do
    calculate :display_label, :string, expr(name) do
      public? true
    end

    calculate :scaled_priority, :atom, {Ash.Test.SemanticManifest.PriorityScaler, []} do
      public? true

      argument :factor, :integer do
        allow_nil? false
        constraints min: 1
      end
    end
  end

  actions do
    defaults [:destroy]

    read :read do
      primary? true
    end

    read :get_by_id do
      get_by :id
    end

    create :create do
      primary? true

      accept [:name, :status, :priority, :external_id, :tags]

      argument :initial_note, :string do
        allow_nil? false
      end

      argument :mood, :atom do
        allow_nil? true
        default :calm
        constraints one_of: [:calm, :excited]
      end

      change set_attribute(:status, :active)
    end

    update :update do
      primary? true
      accept [:name, :status]
    end

    update :set_priority do
      accept []

      argument :priority, :atom do
        allow_nil? false
        constraints one_of: [:low, :high]
      end

      change set_attribute(:priority, arg(:priority))
    end
  end

  code_interface do
    define :create, args: []
    define :create_with_note, action: :create, args: [:initial_note]
    define :get_by_id, action: :read, get_by: [:id]
  end
end
