# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic.TypeTerms do
  @moduledoc """
  Projects `Ash.Info.Manifest.Type` IR into RFC v0 JSON type terms, and
  derives the accepted-vs-normalized split (RFC section 5).

  The kind vocabulary and property names are `Ash.Info.Manifest.Type`'s, plus
  the six net-new kinds a runtime API description does not need: `literal`,
  `literal_union`, `behaviour`, `result`, `page` and `dynamic`. `dynamic` is
  always a legal answer and is the mandatory sink for anything the emitter
  cannot prove (RFC section 8).

  Soundness rule (normative in RFC section 5.3): an emitter must never narrow.
  When the pre-cast domain of a type is not known precisely, the accepted term
  is the normalized term.
  """

  alias Ash.Info.Manifest.Generator.TypeResolver

  @doc """
  Serializes an `%Ash.Info.Manifest.Type{}` to a v0 type term.

  Unlike `Ash.Info.Manifest.JsonSerializer.serialize_type/1`, this emits
  `constraints` (which Ash's serializer drops today; RFC section 3.2) and
  supports the six v0 kinds.
  """
  @spec to_term(Ash.Info.Manifest.Type.t() | nil) :: map() | nil
  def to_term(nil), do: nil

  def to_term(%Ash.Info.Manifest.Type{} = type) do
    term = %{
      "kind" => Atom.to_string(type.kind),
      "name" => type.name,
      "constraints" => sanitize_constraints(type.constraints)
    }

    term =
      term
      |> maybe_put("module", module_string(type.module))
      |> maybe_put("resource_module", module_string(type.resource_module))
      |> maybe_put("instance_of", module_string(type.instance_of))
      |> maybe_put("allow_nil", type.allow_nil?)
      |> maybe_put_values(type)
      |> maybe_put("members", members(type.members))
      |> maybe_put("fields", field_descriptors(type.fields))
      |> maybe_put("element_types", field_descriptors(type.element_types))
      |> maybe_put("item_type", to_term(type.item_type))

    term
  end

  @doc """
  The accepted (pre-cast, `Ash.Type.cast_input/2` domain) term for a
  normalized term, per RFC section 5.3.

  Widens where Ash's casting genuinely accepts a wider surface:

    * enums (`Ash.Type.Enum` or `:atom` with `one_of`) accept the atom form
      plus a **case-insensitive string form** (`ash lib/ash/type/enum.ex`
      `match/1` downcases both sides) — the string arm is therefore an
      unconstrained `string` carrying the case-insensitive set as advisory
      `case_insensitive_one_of` constraints, never a closed `one_of` the
      runtime does not enforce. When the enum module overrides `match/1`
      (e.g. value aliases), no static projection can see the full surface,
      so the atom arm widens to `dynamic(reason: "enum_cast")` as well;
    * UUIDs accept a canonical string or a raw 16-byte binary;
    * named `Ash.Type.NewType` subtypes accept their unwrapped subtype's
      *accepted* surface (a NewType over an enum keeps the string form);
    * composites recurse: `array` widens its `item_type`, `map`/`keyword`
      gain `open: true` and string-key tolerance, `union` widens its
      `members`, `tuple` its `element_types` — `cast_input/2` accepts string
      keys and casts element-wise, so per-child widening propagates.

  RFC section 5.3 is normative: an emitter must never narrow. Where the
  pre-cast surface cannot be proven statically, the wider term (or
  `dynamic`) is emitted.
  """
  @spec accepted_term(map() | nil) :: map() | nil
  def accepted_term(nil), do: nil

  def accepted_term(%{"kind" => "enum", "values" => values} = term) when is_list(values) do
    ci_values = Enum.map(values, &to_string/1)

    atom_form =
      if enum_match_overridden?(term) do
        dynamic("enum_cast", %{
          values: values,
          note: "match/1 is overridden; the cast surface is not statically visible"
        })
      else
        %{
          "kind" => "literal_union",
          "name" => "LiteralUnion",
          "values" => values,
          "constraints" => %{}
        }
      end

    union(term, %{
      "members" => [
        enum_member("atom_form", atom_form),
        enum_member("string_form", %{
          "kind" => "string",
          "name" => "String",
          "module" => "Ash.Type.String",
          "constraints" => %{
            "case_insensitive_one_of" => ci_values,
            "note" =>
              "Ash.Type.Enum match/1 compares case-insensitively; the accepted surface is any string whose downcased form matches"
          }
        })
      ]
    })
  end

  def accepted_term(%{"kind" => "type_ref", "module" => module} = term)
      when is_binary(module) do
    cond do
      enum_module?(module) ->
        accepted_term(%{
          "kind" => "enum",
          "name" => term["name"],
          "values" => enum_values(module),
          "constraints" => %{"enum_module" => module}
        })

      new_type_module?(module) ->
        # A NewType casts like its subtype, so the accepted surface is the
        # *accepted* term of the unwrapped type — recursively, so a NewType
        # over an enum keeps the string form.
        {unwrapped, constraints} = TypeResolver.unwrap_new_type(safe_atom(module), [])

        unwrapped
        |> TypeResolver.resolve(unwrapped_constraints(unwrapped, constraints))
        |> to_term()
        |> accepted_term()

      true ->
        recurse_accepted(term)
    end
  end

  def accepted_term(%{"kind" => "uuid"} = term) do
    union(term, %{
      "members" => [
        enum_member("id", term),
        enum_member("raw_binary", %{
          "kind" => "binary",
          "name" => "Binary",
          "module" => "Ash.Type.Binary",
          "constraints" => %{"byte_size" => 16}
        })
      ]
    })
  end

  # Composite containers recurse (S6): a cast accepts string keys and casts
  # element-wise, so the accepted term is the container with each child
  # widened and the container opened where casting is permissive.
  def accepted_term(%{"kind" => kind} = term)
      when kind in ["array", "map", "keyword", "union", "tuple"] do
    term
    |> recurse_accepted()
    |> then(fn term ->
      if kind in ["map", "keyword"] do
        term
        |> Map.put("open", true)
        |> Map.update("fields", [], &open_field_descriptors/1)
      else
        term
      end
    end)
  end

  # Embedded resources and typed structs cast from plain maps with atom or
  # string keys. Without proving the full embedded surface statically, the
  # accepted term is the open map — wider, never narrower (RFC 5.3).
  def accepted_term(%{"kind" => kind} = term)
      when kind in ["embedded_resource", "resource", "struct"] do
    fields =
      term
      |> Map.get("fields", [])
      |> open_field_descriptors()

    %{
      "kind" => "map",
      "name" => "Map",
      "module" => "Ash.Type.Map",
      "constraints" => %{
        "original_kind" => kind,
        "module" => term["module"],
        "note" => "embedded/struct input casts from a map with atom or string keys"
      },
      "open" => true,
      "fields" => fields
    }
  end

  def accepted_term(term), do: term

  # Per-child widening for the composite kinds.
  defp recurse_accepted(%{"kind" => "array"} = term) do
    Map.update(term, "item_type", nil, fn item -> accepted_term(item) || item end)
  end

  defp recurse_accepted(%{"kind" => "union"} = term) do
    Map.update(term, "members", [], fn members ->
      Enum.map(members, fn member ->
        Map.update(member, "type", nil, fn type -> accepted_term(type) || type end)
      end)
    end)
  end

  defp recurse_accepted(%{"kind" => "tuple"} = term) do
    Map.update(term, "element_types", [], fn elements ->
      Enum.map(elements, fn element ->
        Map.update(element, "type", nil, fn type -> accepted_term(type) || type end)
      end)
    end)
  end

  defp recurse_accepted(%{"kind" => "map"} = term) do
    Map.update(term, "fields", [], fn fields ->
      Enum.map(fields, fn field ->
        Map.update(field, "type", nil, fn type -> accepted_term(type) || type end)
      end)
    end)
  end

  defp recurse_accepted(%{"kind" => "keyword"} = term) do
    Map.update(term, "fields", [], fn fields ->
      Enum.map(fields, fn field ->
        Map.update(field, "type", nil, fn type -> accepted_term(type) || type end)
      end)
    end)
  end

  defp recurse_accepted(term), do: term

  # Accepted map/keyword entries tolerate atom-or-string keys at the cast
  # boundary, and key presence is optional unless proven otherwise.
  defp open_field_descriptors(fields) when is_list(fields) do
    Enum.map(fields, fn field ->
      field
      |> Map.put("name_repr", "atom_or_string")
      |> Map.put("required", false)
    end)
  end

  defp open_field_descriptors(other), do: other

  # Is `match/1` overridden on this enum module? The generated default is
  # exhaustive and returns an error tuple for unknown values. A *widening*
  # override returns {:ok, _} for a value outside `values/0`; a
  # non-exhaustive override raises FunctionClauseError where the default
  # would return an error. Either observation means the cast surface is not
  # statically visible, so the emitter must widen (RFC 5.3).
  defp enum_match_overridden?(%{"constraints" => %{"enum_module" => module}})
       when is_binary(module) do
    case safe_atom(module) do
      atom when is_atom(atom) ->
        probe = :__ash_semantic_manifest_cast_probe__

        try do
          case atom.match(probe) do
            # The generated default is exhaustive and can only return :error
            # for a value outside values/0 — an {:ok, _} means a widening
            # override the emitter cannot see through.
            {:ok, _} -> true
            _ -> false
          end
        rescue
          # A non-exhaustive override raises where the default would return
          # :error; its alias clauses are invisible to static projection.
          FunctionClauseError -> true
          _ -> false
        end

      _ ->
        false
    end
  end

  defp enum_match_overridden?(_term), do: false

  @doc """
  Builds the two contracts of a typed slot (RFC section 5.1):
  `%{"accepted" => term, "normalized" => term}`.
  """
  @spec typed_slot(Ash.Info.Manifest.Type.t() | nil) :: map()
  def typed_slot(type) do
    normalized = to_term(type)
    %{"accepted" => accepted_term(normalized), "normalized" => normalized}
  end

  @doc """
  Collects the named-type modules referenced by a type term (`kind=type_ref`),
  for the module-scoped `types` table (RFC section 4.1).
  """
  @spec collect_named_types(term(), MapSet.t()) :: MapSet.t()
  def collect_named_types(nil, acc), do: acc

  def collect_named_types(%{} = term, acc) when not is_struct(term) do
    if term["kind"] == "type_ref" and is_binary(term["module"]) do
      MapSet.put(acc, term["module"])
    else
      Enum.reduce(term, acc, fn {_k, v}, acc -> collect_named_types(v, acc) end)
    end
  end

  def collect_named_types(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_named_types/2)

  def collect_named_types(_other, acc), do: acc

  @doc """
  Resolves a named type module into a full `types`-table entry (`namedType`):
  same shape as a type term, with `module` mandatory.
  """
  @spec named_type_entry(String.t()) :: map() | nil
  def named_type_entry(module) when is_binary(module) do
    atom = safe_atom(module)

    if atom do
      type = TypeResolver.resolve_definition(atom)
      to_term(type) |> Map.put("module", module)
    end
  end

  # --- internals ------------------------------------------------------------

  defp union(original_term, extra) do
    constraints = Map.get(original_term, "constraints") || %{}

    original_term
    |> Map.merge(extra)
    |> Map.put("kind", "union")
    |> Map.put("name", "Union")
    |> Map.put("module", "Ash.Type.Union")
    |> Map.put("constraints", Map.put(constraints, "original_kind", original_term["kind"]))
  end

  defp enum_member(name, type) do
    %{"name" => name, "type" => type}
  end

  defp members(nil), do: nil

  defp members(members) when is_list(members) do
    Enum.map(members, fn member ->
      %{"name" => Atom.to_string(member.name), "type" => to_term(member.type)}
      |> maybe_put("description", Map.get(member, :description))
      |> maybe_put("tag", atom_string(Map.get(member, :tag)))
      |> maybe_put("tag_value", Map.get(member, :tag_value))
    end)
  end

  defp field_descriptors(nil), do: nil

  defp field_descriptors(fields) when is_list(fields) do
    Enum.map(fields, fn field ->
      %{"name" => Atom.to_string(field.name), "type" => to_term(field.type)}
      |> maybe_put("allow_nil", Map.get(field, :allow_nil?))
      |> maybe_put("description", Map.get(field, :description))
    end)
  end

  @doc false
  def sanitize_constraints(nil), do: %{}

  def sanitize_constraints(constraints) when is_map(constraints) and not is_struct(constraints) do
    Map.new(constraints, fn {k, v} -> {value_key(k), sanitize_value(v)} end)
  end

  def sanitize_constraints(constraints) when is_list(constraints) do
    constraints
    |> Enum.with_index()
    |> Map.new(fn
      {{k, v}, _i} -> {value_key(k), sanitize_value(v)}
      {v, i} -> {Integer.to_string(i), sanitize_value(v)}
    end)
  end

  def sanitize_constraints(other), do: %{"repr" => bounded_inspect(other)}

  defp value_key(k) when is_binary(k), do: k
  defp value_key(k) when is_atom(k), do: Atom.to_string(k)
  defp value_key(k), do: inspect(k)

  # RFC section 8: anonymous functions, pids/refs/ports, compiled regexes,
  # runtime structs and opaque terms must never be serialized raw. Each gets
  # exactly one legal rendering: a `dynamic` node with a machine-readable
  # reason and a bounded repr.
  defp sanitize_value(value) when is_function(value) do
    dynamic("anonymous_function", value)
  end

  defp sanitize_value(value) when is_pid(value) or is_reference(value) or is_port(value) do
    dynamic("runtime_reference", value)
  end

  defp sanitize_value(%Regex{} = regex) do
    %{
      "kind" => "struct",
      "name" => "Regex",
      "module" => "Ash.Type.Struct",
      "instance_of" => "Regex",
      "constraints" => %{"source" => regex.source |> IO.iodata_to_binary(), "opts" => regex.opts}
    }
  end

  defp sanitize_value(%MapSet{} = set), do: Enum.map(set, &sanitize_value/1)

  defp sanitize_value(%Macro.Env{}) do
    # RFC section 8.5: Macro.Env must be dropped, never projected.
    dynamic("opaque_struct", nil)
  end

  defp sanitize_value(%module{} = value)
       when module in [Date, Time, DateTime, NaiveDateTime, Decimal, Range, Version] do
    # Plain-data stdlib structs survive as their inspected Elixir source form.
    bounded_inspect(value)
  end

  defp sanitize_value(%{} = map) when not is_struct(map) do
    map
    |> Enum.map(fn {k, v} -> {value_key(k), sanitize_value(v)} end)
    |> Map.new()
  end

  defp sanitize_value(%_{} = value) do
    # RFC section 8.6: any struct whose internal representation is private
    # gets the dynamic rendering, never its raw map shape.
    dynamic("opaque_struct", value)
  end

  defp sanitize_value(list) when is_list(list), do: Enum.map(list, &sanitize_value/1)

  defp sanitize_value(tuple) when is_tuple(tuple),
    do: Enum.map(Tuple.to_list(tuple), &sanitize_value/1)

  defp sanitize_value(atom) when is_atom(atom) and not is_boolean(atom), do: Atom.to_string(atom)

  defp sanitize_value(value) when is_binary(value) or is_integer(value) or is_boolean(value),
    do: value

  defp sanitize_value(nil), do: nil

  defp sanitize_value(float) when is_float(float), do: inspect(float)

  defp sanitize_value(other), do: dynamic("unsupported_option_type", other)

  defp dynamic(reason, value), do: dynamic_term(reason, value)

  @doc """
  Sanitizes an arbitrary plain-data option value for the document: RFC
  section 8 prohibitions become `dynamic` nodes, atoms render without the
  colon, floats carry their Elixir source string. The single copy of this
  responsibility — policy check opts and section options both route here.
  """
  def sanitize_plain(value), do: sanitize_value(value)

  @doc false
  def bounded_inspect(value) do
    value
    |> inspect(limit: 10, printable_limit: 200, pretty: false)
    |> String.slice(0, 400)
  end

  @doc """
  The mandatory sink (RFC sections 5.2 and 8): a `dynamic` type term with a
  machine-readable reason and an optional bounded repr.
  """
  def dynamic_term(reason, value)

  def dynamic_term(reason, nil),
    do: %{"kind" => "dynamic", "name" => "Dynamic", "reason" => reason}

  def dynamic_term(reason, value) do
    %{
      "kind" => "dynamic",
      "name" => "Dynamic",
      "reason" => reason,
      "repr" => bounded_inspect(value)
    }
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_put_values(term, %Ash.Info.Manifest.Type{values: values}) when is_list(values),
    do: Map.put(term, "values", Enum.map(values, &serialize_value/1))

  defp maybe_put_values(term, _type), do: term

  # Enum/NewType `values` may contain atoms or arbitrary literals. Per RFC
  # section 7.2, atoms render without the colon; floats carry their Elixir
  # source string so they round-trip.
  defp serialize_value(value) when is_atom(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp serialize_value(value) when is_float(value), do: inspect(value)

  defp serialize_value(value) when is_tuple(value),
    do: Enum.map(Tuple.to_list(value), &serialize_value/1)

  defp serialize_value(list) when is_list(list), do: Enum.map(list, &serialize_value/1)
  defp serialize_value(value), do: value

  defp module_string(nil), do: nil
  defp module_string(module) when is_atom(module), do: inspect(module)

  defp atom_string(nil), do: nil
  defp atom_string(atom) when is_atom(atom), do: Atom.to_string(atom)

  # Rebuild a module atom from its dotted string without ever creating a new
  # atom (RFC section 8.3): module atoms are prefixed with "Elixir." and
  # always already exist at emit time, so to_existing_atom cannot leak.
  defp safe_atom(module) do
    String.to_existing_atom("Elixir." <> module)
  rescue
    _ -> nil
  end

  defp enum_module?(module) do
    case safe_atom(module) do
      nil -> false
      atom -> TypeResolver.named_type_module?(atom) and implements_enum?(atom)
    end
  end

  defp enum_values(module) when is_binary(module) do
    case safe_atom(module) do
      atom when is_atom(atom) ->
        if Code.ensure_loaded?(atom) == true and function_exported?(atom, :values, 0) do
          Enum.map(atom.values(), &serialize_value/1)
        else
          []
        end

      _ ->
        []
    end
  end

  defp implements_enum?(atom) do
    Code.ensure_loaded?(atom) == true and Spark.implements_behaviour?(atom, Ash.Type.Enum)
  end

  defp new_type_module?(module) do
    case safe_atom(module) do
      nil -> false
      atom -> Code.ensure_loaded?(atom) == true and Ash.Type.NewType.new_type?(atom)
    end
  end

  # After unwrapping a NewType, its do_init-produced constraints are valid for
  # the subtype; use them when the subtype expects a keyword list.
  defp unwrapped_constraints(_unwrapped, constraints), do: constraints
end
