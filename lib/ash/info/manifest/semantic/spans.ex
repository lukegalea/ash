# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic.Spans do
  @moduledoc """
  Projects Spark source annotations into RFC v0 source spans.

  Spark stores annotations as `:erl_anno`-compatible property lists
  (`[file: charlist, location: line_or_tuple, end_location: ...]`) on
  entities (`%Spark.Dsl.Entity.Meta{}`), sections (`section_anno`) and
  section options (`opts_anno`). See RFC section 4.5.

  Fidelity enum:

    * `"exact"` — `{line, column}` start and a trustworthy end location.
    * `"start_only"` — `{line, column}` start, no usable end.
    * `"line_only"` — start location was a bare line number.
    * `"absent"` — no annotation at all; emitters represent this as `nil`.

  An end location that sorts *before* the start is not trustworthy (Spark
  records best-effort end locations whose provenance varies by OTP version
  and do-block shape), so it is dropped rather than emitted.
  """

  @type span :: %{
          required(String.t()) => String.t(),
          required(String.t()) => position(),
          optional(String.t()) => position() | nil,
          required(String.t()) => String.t()
        }

  @type position :: %{String.t() => pos_integer() | nil}

  @doc """
  Converts an `:erl_anno`-compatible annotation into a span map, or `nil`
  when no annotation is available (the normal case without `debug_info`).
  """
  @spec from_anno(term(), keyword()) :: span() | nil
  def from_anno(nil, _opts), do: nil

  def from_anno(anno, opts) when is_list(anno) or is_integer(anno) do
    file = anno_file(anno, opts)

    if is_nil(file) do
      # An annotation with no usable file cannot be addressed back to source.
      nil
    else
      start_pos = anno_position(:erl_anno.location(anno))
      end_pos = trustworthy_end(anno, start_pos)
      fidelity = fidelity(start_pos, end_pos)

      span = %{
        "file" => file,
        "start" => start_pos,
        "fidelity" => fidelity
      }

      if end_pos do
        Map.put(span, "end", end_pos)
      else
        Map.put(span, "end", nil)
      end
    end
  end

  def from_anno(_other, _opts), do: nil

  @doc """
  Builds a `property_spans` map (option name -> span) from a
  `%Spark.Dsl.Entity.Meta{}.properties_anno` map or an `opts_anno` keyword list.
  """
  @spec property_spans(term(), keyword()) :: %{String.t() => span() | nil}
  def property_spans(nil, _opts), do: %{}

  def property_spans(annos, opts) when is_map(annos) or is_list(annos) do
    annos
    |> Enum.reject(fn {k, _v} -> k in [:file, :location, :end_location] end)
    |> Map.new(fn {key, anno} -> {Atom.to_string(key), from_anno(anno, opts)} end)
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  def property_spans(_other, _opts), do: %{}

  @doc """
  Normalizes a compile-time file reference (charlist or binary) to a
  repo-relative POSIX path, as required by RFC section 4.5.

  Returns `nil` for `:undefined` / empty inputs.
  """
  @spec normalize_file(term()) :: String.t() | nil
  def normalize_file(file) when is_list(file), do: normalize_file(IO.iodata_to_binary(file))

  def normalize_file(file) when is_binary(file) and file != "" do
    file
    |> expand_relative_to_cwd()
    |> String.replace_trailing("/", "")
    |> Path.relative_to_cwd()
    |> then(fn path ->
      if path == :badpath or String.starts_with?(path, "/") do
        # Cannot be relativized (compiled under a different root). Fall back to
        # the segments after the last known repo boundary so the path stays
        # relative and POSIX.
        relative_fallback(path)
      else
        path
      end
    end)
  end

  def normalize_file(_), do: nil

  defp anno_file(anno, opts) do
    case Keyword.get(opts, :file) do
      nil ->
        case :erl_anno.file(anno) do
          :undefined -> nil
          charlist -> normalize_file(charlist)
        end

      override ->
        normalize_file(override)
    end
  end

  defp anno_position(location) when is_integer(location) do
    %{"line" => location, "column" => nil}
  end

  defp anno_position({line, column}) when is_integer(line) and is_integer(column) do
    %{"line" => line, "column" => column}
  end

  defp anno_position(_), do: %{"line" => 1, "column" => nil}

  defp trustworthy_end(anno, start_pos) do
    case :erl_anno.end_location(anno) do
      :undefined -> nil
      nil -> nil
      location -> end_position(location, start_pos)
    end
  end

  defp end_position(location, start_pos) do
    pos = anno_position(location)

    if position_gte(pos, start_pos) do
      pos
    else
      nil
    end
  end

  defp position_gte(%{"line" => l, "column" => c}, %{"line" => sl, "column" => sc}) do
    l > sl or (l == sl and (is_nil(sc) or (not is_nil(c) and c >= sc)))
  end

  defp fidelity(%{"column" => nil}, _end_pos), do: "line_only"
  defp fidelity(_start, nil), do: "start_only"
  defp fidelity(_start, _end_pos), do: "exact"

  defp expand_relative_to_cwd(path) do
    if Path.type(path) == :relative do
      Path.expand(path, File.cwd!())
    else
      Path.expand(path)
    end
  end

  defp relative_fallback(path) do
    path
    |> String.split("/")
    |> Enum.drop_while(&(&1 not in ["lib", "test", "apps", "priv"]))
    |> case do
      [] -> String.trim_leading(path, "/")
      segments -> Enum.join(segments, "/")
    end
  end
end
