# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

# Call sites with an UNKNOWN (typo'd) extra key — dialyzer DOES report this:
# the generated input type is a closed map (`%{required(:name) => String.t(),
# optional(:kind) => ..., ...}`), so a map carrying an unknown key does not
# belong to the type and the call is flagged as failing. This matches the
# runtime, where unknown inputs are rejected by the action. The script
# asserts warnings occur for this module.
#
# The genuine gap: because the params position is a union
# (`input() | keyword() | nil`), a typo'd KEYWORD list (`[nmae: "x"]`) is not
# caught — `keyword()` accepts any keyword list.

defmodule DialyzerFixtures.CallsExtraKey do
  def run do
    # unknown key :nmae (typo) alongside the required :name key
    _ = DialyzerFixtures.Thing.create!(%{nmae: "typo", name: "x"}, [])

    :ok
  end
end
