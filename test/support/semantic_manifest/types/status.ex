# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.Types.Status do
  @moduledoc "An Ash.Type.Enum, hoisted into the semantic manifest's types table."
  use Ash.Type.Enum, values: [:draft, :active, :archived]
end
