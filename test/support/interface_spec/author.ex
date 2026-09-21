# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Author do
  @moduledoc """
  Integer-primary-key destination so Comment's `belongs_to` with an
  `attribute_type :integer` override (required to match this PK) is valid.
  """
  use Ash.Resource,
    domain: Ash.Test.InterfaceSpec.Domain,
    data_layer: Ash.DataLayer.Ets,
    primary_read_warning?: false

  ets do
    private? true
  end

  attributes do
    integer_primary_key :id
  end

  actions do
    defaults [:read]
  end
end
