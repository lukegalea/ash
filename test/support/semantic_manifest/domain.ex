# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.SemanticManifest.Domain do
  @moduledoc """
  Test domain for the v0 semantic manifest (`Ash.Info.Manifest.Semantic`)
  integration tests. Uses its own otp_app so it does not perturb the
  app-scoped manifest fixtures under `Ash.Test.Manifest`.
  """
  use Ash.Domain,
    otp_app: :ash_semantic_manifest_test

  resources do
    resource Ash.Test.SemanticManifest.Project
    resource Ash.Test.SemanticManifest.Owner
  end
end
