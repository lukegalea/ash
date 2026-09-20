# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic.Canonical do
  @moduledoc """
  Canonical JSON encoding and digest helpers for the semantic manifest.

  Implements the canonical form required by `docs/rfc/semantic-manifest-v0.md`
  section 7.2:

    1. UTF-8, no BOM.
    2. Object keys sorted by Unicode code point (byte order for UTF-8 binaries).
    3. No insignificant whitespace.
    4. Integers without exponent or trailing `.0`. Floats never appear in a
       conforming document (they are carried as literal terms with a string
       `value`); if one reaches the hasher anyway it is rendered as its Elixir
       source string.
    5. Atoms are strings without the leading colon.
    6. `null` is explicit for "known to be absent".
    7. Arrays preserve order.

  Digests are `sha256` over the canonical form, truncated to 128 bits and
  rendered as `"sha256:" <> 32 lowercase hex characters` (RFC section 4.4).
  """

  @doc """
  Encodes a term to its canonical JSON string form.

  Accepts only the value shapes a conforming semantic manifest contains:
  string-keyed maps, lists, binaries, integers, booleans, nil and atoms.
  Structs are never valid document values (RFC section 8.6: no opaque struct
  internals), so a struct reaching the hasher is an emitter bug — but the
  hash stays total (and matches how the emitter stringifies the value) by
  rendering it with bounded `inspect/1` instead of crashing on a missing
  Enumerable protocol.
  """
  @spec encode(term()) :: String.t()
  def encode(term), do: IO.iodata_to_binary(encode_term(term))

  @doc """
  `sha256` over the canonical encoding, truncated to 128 bits:
  `"sha256:" <> 32 lowercase hex characters`.
  """
  @spec digest(term()) :: String.t()
  def digest(term) do
    "sha256:" <>
      binary_part(Base.encode16(:crypto.hash(:sha256, encode(term)), case: :lower), 0, 32)
  end

  @doc """
  `sha256` over raw bytes (used for `files[].digest`), same truncation.
  """
  @spec digest_bytes(binary()) :: String.t()
  def digest_bytes(bytes) when is_binary(bytes) do
    "sha256:" <> binary_part(Base.encode16(:crypto.hash(:sha256, bytes), case: :lower), 0, 32)
  end

  defp encode_term(%{} = map) when not is_struct(map) do
    entries =
      map
      |> Enum.map(fn {k, v} -> {encode_key(k), encode_term(v)} end)
      |> Enum.sort_by(fn {k, _} -> k end)

    [?{, Enum.map_intersperse(entries, ?,, fn {k, v} -> [encode_string(k), ?:, v] end), ?}]
  end

  # RFC section 8.6: opaque struct internals must never be serialized as
  # objects. Non-Enumerable structs (Decimal, Date, ...) crashed here before;
  # they render as their bounded inspect, exactly as the emitter stringifies
  # them, so hashes.manifest stays verifiable through Jason round-trips.
  defp encode_term(%_{} = struct) do
    encode_string(inspect_string(struct))
  end

  defp encode_term(list) when is_list(list) do
    [?[, Enum.map_intersperse(list, ?,, &encode_term/1), ?]]
  end

  defp encode_term(binary) when is_binary(binary), do: encode_string(binary)

  defp encode_term(atom) when is_atom(atom) and not is_boolean(atom),
    do: encode_string(Atom.to_string(atom))

  defp encode_term(nil), do: "null"
  defp encode_term(true), do: "true"
  defp encode_term(false), do: "false"

  defp encode_term(int) when is_integer(int), do: Integer.to_string(int)

  defp encode_term(float) when is_float(float),
    do: encode_string(inspect(float))

  defp encode_term(other), do: encode_string(inspect(other))

  # Jason is already a dependency and handles JSON string escaping correctly.
  defp encode_string(binary) when is_binary(binary), do: Jason.encode!(binary)

  defp inspect_string(term) do
    term
    |> inspect(limit: 10, printable_limit: 200)
    |> String.slice(0, 400)
  end

  defp encode_key(key) when is_binary(key), do: key
  defp encode_key(key) when is_atom(key), do: Atom.to_string(key)
  defp encode_key(key), do: inspect(key)
end
