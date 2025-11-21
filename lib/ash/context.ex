defmodule Ash.Context do
  @moduledoc """
  Functions for working with the context provided to various callbacks in Ash.
  """

  @type context_keyword_list :: [
          {:actor, Ash.Resource.t()},
          {:authorize?, boolean()},
          {:tracer, Ash.Tracer.t()},
          {:tenant, Ash.Resource.t()}
        ]

  @doc """
  Copies keys from the given context map into a keyword list. Does *not* copy the `:domain` key.

  Keys copied:

  * `:actor`
  * `:authorize?`
  * `:tracer`
  * `:tenant`
  """
  @spec to_opts(map(), Keyword.t()) :: context_keyword_list()
  def to_opts(map, opts \\ []) when is_map(map) do
    opts
    |> add_if_present(map, :actor)
    |> add_if_present(map, :authorize?)
    |> add_if_present(map, :tracer)
    |> add_tracer_from_private(map)
    |> add_if_present(map, :tenant)
  end

  defp add_tracer_from_private(opts, map) when is_map(map) do
    case map do
      %{private: %{tracer: tracer}} when not is_nil(tracer) ->
        Keyword.put_new(opts, :tracer, tracer)

      _ ->
        opts
    end
  end

  defp add_tracer_from_private(opts, _), do: opts

  defp add_if_present(opts, map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> Keyword.put_new(opts, key, value)
      :error -> opts
    end
  end
end
