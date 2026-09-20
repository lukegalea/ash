# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Status do
  @moduledoc false
  use Ash.Type.Enum, values: [:draft, :published, :archived]
end
