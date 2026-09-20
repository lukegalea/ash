# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

# Call sites with a MISSING REQUIRED KEY — against the generated input type
# (`register_thing_input :: %{required(:name) => String.t(), ...}`), a map
# without `:name` does not belong to the params type, so dialyzer reports a
# failing call. The script asserts warnings occur for this module.

defmodule DialyzerFixtures.CallsMissingRequiredKey do
  def run do
    # missing the required :name key
    _ = DialyzerFixtures.Domain.register_thing!(%{kind: :widget}, [])

    :ok
  end
end
