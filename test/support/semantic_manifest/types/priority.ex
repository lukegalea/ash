# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.Types.Priority do
  @moduledoc """
  An enum whose `match/1` is overridden with a value alias. The alias's
  accepted surface is invisible to static projection, so the semantic
  emitter must widen the accepted term (RFC section 5.3) instead of
  claiming a closed literal union.
  """
  use Ash.Type.Enum, values: [:low, :high]

  def match(:medium), do: {:ok, :high}
end
