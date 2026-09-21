# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.InterfaceSpec.Comment do
  @moduledoc """
  Companion fixture exposing an interface named `create` so that the domain
  host must disambiguate the generated named input type from Post's.

  Also exercises accepted `belongs_to` foreign-key inputs: an optional FK with
  the default `:uuid` attribute type (`post_id`), a required FK with an
  `attribute_type` override (`author_id`, `:integer`), the same FK accepted on
  an update action, and an FK passed positionally via interface args.
  """
  use Ash.Resource,
    domain: Ash.Test.InterfaceSpec.Domain,
    data_layer: Ash.DataLayer.Ets,
    primary_read_warning?: false

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id

    attribute :body, :string do
      allow_nil? false
      public? true
    end
  end

  relationships do
    # optional FK with the default :uuid attribute type → `post_id`
    belongs_to :post, Ash.Test.InterfaceSpec.Post

    # required FK with an attribute-type override → `author_id` (:integer)
    belongs_to :author, Ash.Test.InterfaceSpec.Author do
      attribute_type :integer
      allow_nil? false
    end
  end

  actions do
    defaults [:read]

    create :create do
      accept [:body, :post_id, :author_id]
    end

    update :retarget do
      accept [:post_id]
    end
  end

  code_interface do
    define :create
    define :retarget
    define :repost, action: :retarget, args: [:post_id]
  end
end
