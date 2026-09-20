# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.EmbeddedNote do
  @moduledoc "Embedded resource fixture for the accepted-surface widening tests."
  use Ash.Resource,
    data_layer: :embedded,
    primary_read_warning?: false

  attributes do
    attribute :body, :string do
      allow_nil? false
      public? true
    end

    attribute :pinned, :boolean do
      public? true
      default false
    end
  end
end
