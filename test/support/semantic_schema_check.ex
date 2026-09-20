# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.Support.SemanticSchemaCheck do
  @moduledoc """
  Structural validation of semantic-manifest v0 documents against the
  machine-checkable contract in `test/fixtures/semantic-manifest-v0.schema.json`
  (JSON Schema draft 2020-12).

  This is *not* a general JSON Schema processor. It hand-implements the parts
  of that specific schema an emitter must satisfy: required keys, the
  `additionalProperties: false` key sets, the regex constraints (module names,
  digests, symbol ids, relative paths), the enums (`fidelity`, `id_stability`,
  `name_repr`, `strategies`), and the conditional `type` rules (`dynamic`
  needs `reason`, `enum` needs `values`, `array` needs `item_type`, `type_ref`
  needs `module` or `symbol`). The full schema is kept in fixtures so a real
  JSON Schema validator can be swapped in later; the known limitation is
  documented in the test that uses this module.

  Every function takes the accumulated errors first and returns the new list,
  so nothing is silently dropped.
  """

  @digest ~r/^sha256:[0-9a-f]{32}$/
  @module_name ~r/^[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*$/
  @symbol_id ~r/^ash:v0:[A-Z][A-Za-z0-9_.]*#.+$/
  @fidelities ~w(exact start_only line_only absent)

  @base_keys ~w(id kind name id_stability previous_ids dsl_path span property_spans provenance hashes doc deprecated public sensitive tags)

  @top_keys ~w(manifest_version note abridged generated_at emitter toolchain module module_kind extensions files hashes symbols relations diagnostics ash_schema_version types)

  @type_keys ~w(kind name module allow_nil constraints values members fields element_types item_type instance_of resource_module open key_type value_type symbol value ok error strategies reason repr)

  @known_kinds ~w(resource section attribute action argument relationship calculation aggregate policy code_interface_function)

  @spec validate!(map()) :: :ok
  def validate!(doc) when is_map(doc) do
    case check(doc) do
      [] ->
        :ok

      errors ->
        raise "document does not satisfy semantic-manifest-v0.schema.json:\n" <>
                Enum.join(Enum.map(errors, &("  - " <> &1)), "\n")
    end
  end

  @spec check(map()) :: [String.t()]
  def check(doc) when is_map(doc) do
    doc
    |> top_level([])
    |> files(doc["files"])
    |> hashes(doc["hashes"])
    |> symbols(doc["symbols"])
    |> relations(doc["relations"])
    |> diagnostics(doc["diagnostics"])
    |> named_types(doc["types"])
  end

  # --- top level -------------------------------------------------------------

  defp top_level(doc, errors) do
    errors
    |> require(
      doc,
      ~w(manifest_version emitter toolchain module module_kind extensions files hashes symbols relations),
      "document"
    )
    |> extra(doc, @top_keys, "document")
    |> eq(doc["manifest_version"], "0", "manifest_version")
    |> string(doc["module_kind"], "module_kind")
    |> module_name(doc["module"], "module")
    |> emitter(doc["emitter"])
    |> toolchain(doc["toolchain"])
    |> string_or_nil(doc["ash_schema_version"], "ash_schema_version")
    |> each(doc["extensions"], &module_name(&2, &1, "extensions entry"))
  end

  defp emitter(errors, %{} = e) when not is_struct(e) do
    errors
    |> require(e, ~w(name version), "emitter")
    |> extra(e, ~w(name version), "emitter")
    |> string(e["name"], "emitter.name")
    |> string(e["version"], "emitter.version")
  end

  defp emitter(errors, other), do: ["emitter must be an object, got #{inspect(other)}" | errors]

  defp toolchain(errors, %{} = t) when not is_struct(t) do
    errors
    |> require(t, ~w(elixir otp spark), "toolchain")
    |> extra(t, ~w(elixir otp spark ash debug_info), "toolchain")
    |> string(t["elixir"], "toolchain.elixir")
    |> string(t["otp"], "toolchain.otp")
    |> string(t["spark"], "toolchain.spark")
    |> boolean_or_nil(t["debug_info"], "toolchain.debug_info")
  end

  defp toolchain(errors, other),
    do: ["toolchain must be an object, got #{inspect(other)}" | errors]

  defp hashes(errors, %{} = hashes) when not is_struct(hashes) do
    errors
    |> require(hashes, ~w(inputs manifest), "hashes")
    |> extra(hashes, ~w(inputs manifest), "hashes")
    |> digest(hashes["inputs"], "hashes.inputs")
    |> digest(hashes["manifest"], "hashes.manifest")
  end

  defp hashes(errors, other), do: ["hashes must be an object, got #{inspect(other)}" | errors]

  defp files(errors, file_entries) when is_list(file_entries) and file_entries != [] do
    Enum.reduce(file_entries, errors, fn entry, errors ->
      errors
      |> require(entry, ~w(path digest role), "fileEntry")
      |> extra(entry, ~w(path digest role), "fileEntry")
      |> relative_path(entry["path"], "fileEntry.path")
      |> digest(entry["digest"], "fileEntry.digest")
      |> string(entry["role"], "fileEntry.role")
    end)
  end

  defp files(errors, other),
    do: ["files must be a non-empty array, got #{inspect(other)}" | errors]

  defp relations(errors, rels) when is_list(rels) do
    Enum.reduce(rels, errors, fn rel, errors ->
      errors
      |> require(rel, ~w(from to kind), "relation")
      |> extra(rel, ~w(from to kind note), "relation")
      |> string(rel["from"], "relation.from")
      |> string(rel["to"], "relation.to")
      |> string(rel["kind"], "relation.kind")
    end)
  end

  defp relations(errors, other),
    do: ["relations must be an array, got #{inspect(other)}" | errors]

  defp diagnostics(errors, diags) when is_list(diags) do
    Enum.reduce(diags, errors, fn diag, errors ->
      errors
      |> require(diag, ~w(severity message), "diagnostic")
      |> extra(diag, ~w(severity message span symbol source), "diagnostic")
      |> span(diag["span"])
    end)
  end

  defp diagnostics(errors, _), do: errors

  defp named_types(errors, types) when is_list(types) do
    Enum.reduce(types, errors, fn type, errors ->
      errors = type_term(errors, type, "namedType")

      errors =
        if is_binary(type["module"]),
          do: errors,
          else: ["namedType.module must be a string, got #{inspect(type["module"])}" | errors]

      module_name(errors, type["module"], "namedType.module")
    end)
  end

  defp named_types(errors, _), do: errors

  # --- symbols ----------------------------------------------------------------

  defp symbols(errors, syms) when is_list(syms) do
    Enum.reduce(syms, errors, fn symbol, errors ->
      kind = symbol["kind"]
      errors = base_symbol(symbol, "symbol(#{inspect(kind)})", errors)

      cond do
        kind in @known_kinds -> kind_symbol(symbol, kind, errors)
        is_binary(kind) -> errors
        true -> ["symbol kind must be a string" | errors]
      end
    end)
  end

  defp symbols(errors, other), do: ["symbols must be an array, got #{inspect(other)}" | errors]

  # NOTE: the schema constrains symbols with `unevaluatedProperties: false`,
  # which is evaluated *after* the per-kind oneOf branch. So the base check
  # must not reject kind-specific keys; the kind branch checks the full key
  # set (base ++ kind body), and unknown kinds allow any extra keys.
  defp base_symbol(symbol, ctx, errors) do
    errors
    |> require(symbol, ~w(id kind dsl_path provenance hashes), ctx)
    |> regex(symbol["id"], @symbol_id, ctx <> ".id")
    |> strings(symbol["dsl_path"], ctx <> ".dsl_path")
    |> span(symbol["span"])
    |> property_spans(symbol["property_spans"])
    |> provenance(symbol["provenance"], ctx)
    |> symbol_hashes(symbol["hashes"], ctx)
  end

  defp provenance(errors, steps, _ctx) when is_list(steps) and steps != [] do
    Enum.reduce(steps, errors, fn step, errors ->
      errors
      |> require(step, ~w(stage), "provenanceStep")
      |> extra(step, ~w(stage by span note inferred), "provenanceStep")
      |> string(step["stage"], "provenanceStep.stage")
      |> boolean_or_nil(step["inferred"], "provenanceStep.inferred")
      |> span(step["span"])
      |> module_name_or_nil(step["by"], "provenanceStep.by")
    end)
  end

  defp provenance(errors, other, ctx),
    do: ["#{ctx}.provenance must be a non-empty array, got #{inspect(other)}" | errors]

  defp symbol_hashes(errors, %{} = hashes, ctx) when not is_struct(hashes) do
    errors
    |> require(hashes, ~w(identity shape content), ctx <> ".hashes")
    |> extra(hashes, ~w(identity shape content), ctx <> ".hashes")
    |> digest(hashes["identity"], ctx <> ".hashes.identity")
    |> digest(hashes["shape"], ctx <> ".hashes.shape")
    |> digest(hashes["content"], ctx <> ".hashes.content")
  end

  defp symbol_hashes(errors, other, ctx),
    do: ["#{ctx}.hashes must be an object, got #{inspect(other)}" | errors]

  defp property_spans(errors, nil), do: errors

  defp property_spans(errors, spans) when is_map(spans) and not is_struct(spans) do
    Enum.reduce(spans, errors, fn {_name, span}, errors -> span(errors, span) end)
  end

  defp property_spans(errors, other),
    do: ["property_spans must be an object, got #{inspect(other)}" | errors]

  # --- spans ------------------------------------------------------------------

  defp span(errors, nil), do: errors

  defp span(errors, span) when is_map(span) and not is_struct(span) do
    errors
    |> require(span, ~w(file start fidelity), "span")
    |> extra(span, ~w(file start end fidelity), "span")
    |> relative_path(span["file"], "span.file")
    |> position(span["start"])
    |> position(span["end"])
    |> then(fn errors ->
      if span["fidelity"] in @fidelities do
        errors
      else
        ["span.fidelity #{inspect(span["fidelity"])} not in #{inspect(@fidelities)}" | errors]
      end
    end)
  end

  defp span(errors, other), do: ["span must be null or an object, got #{inspect(other)}" | errors]

  defp position(errors, nil), do: errors

  defp position(errors, pos) when is_map(pos) and not is_struct(pos) do
    errors
    |> require(pos, ~w(line), "position")
    |> extra(pos, ~w(line column), "position")
    |> then(fn errors ->
      if is_integer(pos["line"]) and pos["line"] >= 1,
        do: errors,
        else: ["position.line must be a positive integer" | errors]
    end)
    |> then(fn errors ->
      col = pos["column"]

      if is_nil(col) or (is_integer(col) and col >= 1),
        do: errors,
        else: ["position.column must be null or a positive integer" | errors]
    end)
  end

  defp position(errors, other), do: ["position must be an object, got #{inspect(other)}" | errors]

  # --- type terms -------------------------------------------------------------

  defp type_term(errors, nil, _ctx), do: errors

  defp type_term(errors, type, ctx) when is_map(type) and not is_struct(type) do
    errors = string(errors, type["name"], ctx <> ".name")

    errors =
      case type["kind"] do
        "dynamic" ->
          if is_binary(type["reason"]),
            do: errors,
            else: ["#{ctx}: kind=dynamic requires a reason" | errors]

        "enum" ->
          if is_list(type["values"]),
            do: errors,
            else: ["#{ctx}: kind=enum requires values" | errors]

        "literal_union" ->
          if is_list(type["values"]),
            do: errors,
            else: ["#{ctx}: kind=literal_union requires values" | errors]

        "array" ->
          type_term(errors, type["item_type"], ctx <> ".item_type")

        "result" ->
          errors
          |> type_term(type["ok"], ctx <> ".ok")
          |> type_term(type["error"], ctx <> ".error")

        "page" ->
          strategies = type["strategies"] || []

          if is_list(strategies) and Enum.all?(strategies, &(&1 in ~w(offset keyset))),
            do: errors,
            else: ["#{ctx}: page.strategies must be offset|keyset values" | errors]

        "type_ref" ->
          if is_binary(type["module"]) or is_binary(type["symbol"]),
            do: errors,
            else: ["#{ctx}: kind=type_ref requires module or symbol" | errors]

        kind when is_binary(kind) ->
          errors

        _ ->
          ["#{ctx}: type.kind must be a string" | errors]
      end

    errors = extra(errors, type, @type_keys, ctx <> "(type)")
    errors = constraints(errors, type["constraints"], ctx)

    Enum.reduce(type["members"] || [], errors, fn member, errors ->
      errors
      |> require(member, ~w(name type), ctx <> ".member")
      |> extra(member, ~w(name type description tag tag_value), ctx <> ".member")
      |> type_term(member["type"], ctx <> ".member.type")
    end)
  end

  defp type_term(errors, other, ctx),
    do: ["#{ctx}: expected a type term object, got #{inspect(other)}" | errors]

  defp constraints(errors, nil, _ctx), do: errors

  defp constraints(errors, %{} = constraints, ctx) when not is_struct(constraints) do
    Enum.reduce(constraints, errors, fn {_k, v}, errors ->
      cond do
        is_map(v) and not is_struct(v) ->
          constraints(errors, v, ctx)

        is_map(v) and is_struct(v) ->
          ["#{ctx}: constraint value is a raw struct (RFC 8 violation)" | errors]

        is_function(v) or is_pid(v) or is_port(v) ->
          ["#{ctx}: constraint value is prohibited by RFC 8" | errors]

        true ->
          errors
      end
    end)
  end

  defp constraints(errors, _other, ctx), do: ["#{ctx}: constraints must be an object" | errors]

  # --- per-kind symbol bodies ---------------------------------------------------

  # Per-kind allowed key sets, mirrored from the schema's symbol definitions.
  defp resource_body,
    do: ~w(domain data_layer authorizers primary_key multitenancy struct_type embedded identities)

  defp section_body, do: ~w(options top_level)

  defp attribute_body,
    do:
      ~w(ash_type type allow_nil primary_key writable generated filterable sortable default constraints field_kind has_default select_by_default filter_operators filter_functions filter_custom_expressions)

  defp action_body,
    do:
      ~w(action_type accepted_input normalized_input returns primary accept argument_ids required_inputs pagination transaction requires_atomic changes get metadata)

  defp argument_body,
    do: ~w(ash_type type allow_nil default constraints action_id required has_default)

  defp relationship_body,
    do:
      ~w(relationship_type destination cardinality source_attribute destination_attribute through source_attribute_on_join_resource destination_attribute_on_join_resource allow_nil defines_attribute type filterable sortable)

  defp calculation_body,
    do:
      ~w(calculation_kind ash_type type calculation_module expression argument_ids load filterable sortable constraints field_kind allow_nil writable has_default select_by_default filter_operators filter_functions filter_custom_expressions)

  defp aggregate_body,
    do:
      ~w(field_kind aggregate_kind relationship_path aggregate_field ash_type type allow_nil filterable sortable constraints has_default select_by_default filter_operators filter_functions filter_custom_expressions)

  defp policy_body, do: ~w(policy_kind ordinal condition checks fields access_type error_message)

  defp code_interface_body,
    do:
      ~w(target_module function_name arity variant raising action_ref positional_args params opts success error get_by)

  defp kind_symbol(symbol, "resource", errors),
    do: extra(errors, symbol, @base_keys ++ resource_body(), "symbol(resource)")

  defp kind_symbol(symbol, "section", errors) do
    options = symbol["options"] || []
    errors = extra(errors, symbol, @base_keys ++ section_body(), "symbol(section)")

    Enum.reduce(options, errors, fn {_name, entry}, errors ->
      errors
      |> extra(entry, ~w(value_repr type from_default), "section option")
      |> type_term(entry["type"], "section option type")
    end)
  end

  defp kind_symbol(symbol, "attribute", errors) do
    errors
    |> extra(symbol, @base_keys ++ attribute_body(), "symbol(attribute)")
    |> string(symbol["ash_type"], "attribute.ash_type")
    |> typed_slot(symbol["type"], "attribute.type")
  end

  defp kind_symbol(symbol, "action", errors) do
    accepted = symbol["accepted_input"] || %{}
    normalized = symbol["normalized_input"] || %{}

    errors
    |> require(symbol, ~w(action_type accepted_input normalized_input returns), "symbol(action)")
    |> extra(symbol, @base_keys ++ action_body(), "symbol(action)")
    |> type_term(accepted, "action.accepted_input")
    |> type_term(normalized, "action.normalized_input")
    |> type_term(symbol["returns"], "action.returns")
    |> then(fn errors ->
      fields = accepted["fields"] || []

      if Enum.all?(fields, &(&1["name_repr"] == "atom_or_string")),
        do: errors,
        else: ["action.accepted_input fields must carry name_repr=atom_or_string" | errors]
    end)
    |> then(fn errors ->
      fields = normalized["fields"] || []

      if Enum.all?(fields, &(&1["name_repr"] == "atom")),
        do: errors,
        else: ["action.normalized_input fields must carry name_repr=atom" | errors]
    end)
  end

  defp kind_symbol(symbol, "argument", errors) do
    errors
    |> extra(symbol, @base_keys ++ argument_body(), "symbol(argument)")
    |> string(symbol["ash_type"], "argument.ash_type")
    |> typed_slot(symbol["type"], "argument.type")
  end

  defp kind_symbol(symbol, "relationship", errors) do
    errors
    |> require(symbol, ~w(relationship_type destination cardinality), "symbol(relationship)")
    |> extra(symbol, @base_keys ++ relationship_body(), "symbol(relationship)")
    |> typed_slot(symbol["type"], "relationship.type")
    |> then(fn errors ->
      if symbol["cardinality"] in ~w(one many),
        do: errors,
        else: ["relationship.cardinality must be one|many" | errors]
    end)
  end

  defp kind_symbol(symbol, "calculation", errors) do
    errors
    |> require(symbol, ~w(type calculation_kind), "symbol(calculation)")
    |> extra(symbol, @base_keys ++ calculation_body(), "symbol(calculation)")
    |> string(symbol["ash_type"], "calculation.ash_type")
    |> typed_slot(symbol["type"], "calculation.type")
    |> then(fn errors ->
      if symbol["calculation_kind"] in ~w(expression module),
        do: errors,
        else: ["calculation.calculation_kind must be expression|module" | errors]
    end)
  end

  defp kind_symbol(symbol, "aggregate", errors) do
    errors
    |> require(symbol, ~w(aggregate_kind), "symbol(aggregate)")
    |> extra(symbol, @base_keys ++ aggregate_body(), "symbol(aggregate)")
    |> string_or_nil(symbol["ash_type"], "aggregate.ash_type")
    |> typed_slot(symbol["type"], "aggregate.type")
  end

  defp kind_symbol(symbol, "policy", errors) do
    errors
    |> require(symbol, ~w(policy_kind ordinal checks), "symbol(policy)")
    |> extra(symbol, @base_keys ++ policy_body(), "symbol(policy)")
    |> eq(symbol["id_stability"], "ordinal", "policy.id_stability")
    |> check_list(symbol["condition"], "policy.condition")
    |> check_list(symbol["checks"], "policy.checks")
  end

  defp kind_symbol(symbol, "code_interface_function", errors) do
    errors
    |> require(
      symbol,
      ~w(target_module function_name arity action_ref),
      "symbol(code_interface_function)"
    )
    |> extra(symbol, @base_keys ++ code_interface_body(), "symbol(code_interface_function)")
    |> module_name(symbol["target_module"], "code_interface.target_module")
    |> then(fn errors ->
      if is_integer(symbol["arity"]) and symbol["arity"] >= 0,
        do: errors,
        else: ["code_interface.arity must be a non-negative integer" | errors]
    end)
    |> then(fn errors ->
      ref = symbol["action_ref"]

      if is_map(ref) and not is_struct(ref) and is_binary(ref["resource"]) and
           is_binary(ref["action"]) do
        extra(errors, ref, ~w(resource action symbol), "code_interface.action_ref")
      else
        ["code_interface.action_ref must be an object with resource and action" | errors]
      end
    end)
    |> positional_args(symbol["positional_args"])
  end

  defp kind_symbol(_symbol, _unknown, errors), do: errors

  defp positional_args(errors, args) when is_list(args) do
    Enum.reduce(args, errors, fn arg, errors ->
      errors
      |> require(arg, ~w(name type), "positional_arg")
      |> extra(arg, ~w(name type optional), "positional_arg")
      |> typed_slot(arg["type"], "positional_arg.type")
    end)
  end

  defp positional_args(errors, _other), do: errors

  defp check_list(errors, checks, ctx) when is_list(checks) do
    Enum.reduce(checks, errors, fn check, errors ->
      errors
      |> require(check, ~w(decision check_module), ctx)
      |> extra(check, ~w(decision check_module check_type opts_repr opaque span), ctx)
      |> span(check["span"])
    end)
  end

  defp check_list(errors, nil, _ctx), do: errors
  defp check_list(errors, _other, ctx), do: ["#{ctx} must be an array" | errors]

  defp typed_slot(errors, %{} = slot, ctx) when not is_struct(slot) do
    errors
    |> require(slot, ~w(accepted normalized), ctx <> "(typedSlot)")
    |> extra(slot, ~w(accepted normalized), ctx <> "(typedSlot)")
    |> type_term(slot["accepted"], ctx <> ".accepted")
    |> type_term(slot["normalized"], ctx <> ".normalized")
  end

  defp typed_slot(errors, other, ctx),
    do: ["#{ctx}: expected a typed slot, got #{inspect(other)}" | errors]

  # --- primitives -------------------------------------------------------------

  defp require(errors, map, keys, ctx) when is_map(map) and not is_struct(map) do
    Enum.reduce(keys, errors, fn key, errors ->
      if Map.has_key?(map, key),
        do: errors,
        else: ["#{ctx}: missing required key #{key}" | errors]
    end)
  end

  defp require(errors, other, _keys, ctx),
    do: ["#{ctx}: expected an object, got #{inspect(other)}" | errors]

  defp extra(errors, map, allowed, ctx) when is_map(map) and not is_struct(map) do
    case Map.keys(map) -- allowed do
      [] -> errors
      extras -> ["#{ctx}: additionalProperties not allowed: #{inspect(extras)}" | errors]
    end
  end

  defp extra(errors, _map, _allowed, _ctx), do: errors

  defp each(errors, list, fun) when is_list(list) do
    Enum.reduce(list, errors, fn item, errors -> fun.(item, errors) end)
  end

  defp each(errors, nil, _fun), do: errors
  defp each(errors, other, _fun), do: ["expected an array, got #{inspect(other)}" | errors]

  defp strings(errors, list, _ctx) when is_list(list), do: errors

  defp strings(errors, other, ctx),
    do: ["#{ctx}: must be an array of strings, got #{inspect(other)}" | errors]

  defp string(errors, value, _ctx) when is_binary(value), do: errors

  defp string(errors, value, ctx),
    do: ["#{ctx}: must be a string, got #{inspect(value)}" | errors]

  defp string_or_nil(errors, nil, _ctx), do: errors
  defp string_or_nil(errors, value, ctx), do: string(errors, value, ctx)

  defp boolean_or_nil(errors, nil, _ctx), do: errors
  defp boolean_or_nil(errors, value, _ctx) when is_boolean(value), do: errors

  defp boolean_or_nil(errors, value, ctx),
    do: ["#{ctx}: must be a boolean, got #{inspect(value)}" | errors]

  defp module_name_or_nil(errors, nil, _ctx), do: errors
  defp module_name_or_nil(errors, value, ctx), do: module_name(errors, value, ctx)

  defp module_name(errors, value, ctx) do
    if Regex.match?(@module_name, value || "") do
      errors
    else
      ["#{ctx}: #{inspect(value)} is not a module name" | errors]
    end
  end

  defp regex(errors, value, re, ctx) do
    if Regex.match?(re, value || "") do
      errors
    else
      ["#{ctx}: #{inspect(value)} does not match #{inspect(re.source)}" | errors]
    end
  end

  defp digest(errors, value, ctx) do
    if Regex.match?(@digest, value || "") do
      errors
    else
      ["#{ctx}: #{inspect(value)} is not a truncated sha256 digest" | errors]
    end
  end

  defp relative_path(errors, value, ctx) do
    if is_binary(value) and value != "" and not String.starts_with?(value, "/") do
      errors
    else
      ["#{ctx}: #{inspect(value)} must be a relative POSIX path (RFC 4.5)" | errors]
    end
  end

  defp eq(errors, value, expected, ctx) do
    if value == expected do
      errors
    else
      ["#{ctx}: must equal #{inspect(expected)}, got #{inspect(value)}" | errors]
    end
  end
end
