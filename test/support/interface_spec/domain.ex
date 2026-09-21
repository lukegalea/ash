# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource(Ash.Test.InterfaceSpec.Post)

    resource(Ash.Test.InterfaceSpec.Comment) do
      define :comment, action: :create
    end

    resource(Ash.Test.InterfaceSpec.Author)
  end
end
