# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.Owner do
  @moduledoc "Minimal related resource for relationship/destination symbols."
  use Ash.Resource,
    domain: Ash.Test.SemanticManifest.Domain,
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
  end

  actions do
    defaults [:read, :create, :update, :destroy]
  end
end
