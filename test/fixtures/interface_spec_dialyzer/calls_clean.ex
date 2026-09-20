# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

# Call sites with CORRECT arities and well-typed calls — the dialyzer script
# asserts this module produces zero warnings against the generated specs.

defmodule DialyzerFixtures.CallsClean do
  def run do
    thing = DialyzerFixtures.Domain.register_thing!(%{name: "a", kind: :widget}, [])

    _ = DialyzerFixtures.Thing.create!(%{name: "b", kind: :gadget, count: 2, labels: ["x"]}, [])

    _ =
      DialyzerFixtures.Domain.register_thing(%{name: "c", kind: :widget, count: 1}, [
        labels: ["y"]
      ])

    _ = DialyzerFixtures.Thing.bump(thing, %{count: 3}, [])

    _ = DialyzerFixtures.Thing.describe!("a-name", [])

    {:ok, _} = DialyzerFixtures.Thing.describe("other", [])

    :ok
  end
end
