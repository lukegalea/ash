# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Comment do
  @moduledoc """
  Companion fixture exposing an interface named `create` so that the domain
  host must disambiguate the generated named input type from Post's.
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

    attribute :body, :string do
      allow_nil? false
      public? true
    end
  end

  actions do
    default_accept [:body]
    defaults [:read]

    create :create
  end

  code_interface do
    define :create
  end
end
