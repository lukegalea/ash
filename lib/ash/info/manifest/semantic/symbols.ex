# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic.Symbols do
  @moduledoc """
  Base symbol assembly plus the `resource`, `section`, `policy` and
  `code_interface_function` symbol kinds (RFC section 4.2).

  Symbol ids are structural (RFC section 4.3):
  `ash:v0:<module>#<dsl_path>/<name-or-ordinal>` — never content-hashed, so
  they survive edits and stay diffable. Symbols whose section has no natural
  name (policies) embed their declaration ordinal and are marked
  `id_stability: "ordinal"`.

  The three digests per symbol (RFC section 4.4) are computed over the
  assembled symbol map itself:

    * `identity` — over `{module, dsl_path, name_or_ordinal, kind}`;
    * `shape` — over the semantic payload with `id`, `name`, spans and
      provenance removed ("is this the same thing, possibly renamed?");
    * `content` — over the whole symbol minus `hashes` and spans, so moving a
      declaration down a file never invalidates a semantic cache.
  """

  alias Ash.Info.Manifest.Semantic.{
    Canonical,
    Fields,
    Provenance,
    Spans,
    TypeTerms
  }

  @interface_note ~s(name and arity derived from Ash.CodeInterface; action variants take length\(args\) + 2 params \(params and opts both default\), can variants length\(args\) + 3 with actor leading)

  @doc """
  Recomputes the three digests over an already-assembled symbol map (used by
  builders that assemble symbols outside `build_symbol/7`, e.g. the domain
  shell symbol).
  """
  def remap_hashes(%{"dsl_path" => _} = symbol) do
    name_or_ordinal = symbol["name"] || String.split(symbol["id"], "/") |> List.last()
    finalize(symbol, name_or_ordinal)
  end

  @doc "Structural symbol id: ash:v0:<module>#<dsl_path>/<name-or-ordinal>."
  def symbol_id(module_string, dsl_path, name_or_ordinal)

  def symbol_id(module_string, [], name_or_ordinal) do
    "ash:v0:" <> module_string <> "#" <> name_or_ordinal
  end

  def symbol_id(module_string, dsl_path, name_or_ordinal) do
    "ash:v0:" <> module_string <> "#" <> Enum.join(dsl_path, "/") <> "/" <> name_or_ordinal
  end

  @doc """
  Builds a base symbol (id, kind, name, dsl_path, span, property_spans,
  provenance, hashes) and merges the kind-specific body into it.

  `anno` and `props_anno` are the Spark annotation and per-property annotation
  map recorded for the declaration (already extracted from the entity's
  `__spark_metadata__` by the caller, so synthetic entities can pass `nil`).
  """
  def build_symbol(kind, name, dsl_path, anno, props_anno, ctx, body) do
    name_or_ordinal = name_or_ordinal(name, body)

    provenance_opts =
      ctx.opts
      |> Keyword.take([:spans_available?, :section_declared?])

    %{
      "id" => symbol_id(ctx.module_string, dsl_path, name_or_ordinal),
      "kind" => kind,
      "name" => if(is_nil(name), do: nil, else: name_or_ordinal(name, body)),
      "dsl_path" => dsl_path
    }
    |> Map.merge(body)
    |> Map.put("span", Spans.from_anno(anno, []))
    |> Map.put("property_spans", Spans.property_spans(props_anno, []))
    |> Map.put("provenance", Provenance.for_entity(anno, ctx.module_file, provenance_opts))
    |> Map.put("id_stability", if(is_nil(name), do: "ordinal", else: "named"))
    |> finalize(nil)
  end

  defp name_or_ordinal(nil, %{"ordinal" => ordinal}) when is_integer(ordinal),
    do: Integer.to_string(ordinal)

  defp name_or_ordinal(nil, _body), do: nil
  defp name_or_ordinal(name, _body) when is_binary(name), do: name
  defp name_or_ordinal(name, _body), do: Atom.to_string(name)

  defp finalize(symbol, name_or_ordinal_override) do
    ordinal? = symbol["id_stability"] == "ordinal"

    identity_name =
      if ordinal? and symbol["ordinal"] != nil do
        Integer.to_string(symbol["ordinal"])
      else
        base =
          name_or_ordinal_override || symbol["name"] ||
            symbol["id"] |> String.split("/") |> List.last()

        # code-interface identities include the arity, matching the id
        case symbol["arity"] do
          arity when is_integer(arity) and is_binary(base) ->
            base <> "/" <> Integer.to_string(arity)

          _ ->
            base
        end
      end

    symbol
    |> Map.put(
      "hashes",
      %{
        "identity" =>
          Canonical.digest(%{
            "module" => module_from_id(symbol["id"]),
            "dsl_path" => symbol["dsl_path"],
            "name_or_ordinal" => identity_name,
            "kind" => symbol["kind"]
          }),
        "shape" => Canonical.digest(shape_payload(symbol)),
        "content" => Canonical.digest(content_payload(symbol))
      }
    )
  end

  defp module_from_id("ash:v0:" <> rest), do: rest |> String.split("#") |> List.first()

  defp shape_payload(symbol),
    do: Map.drop(symbol, ["id", "name", "hashes", "span", "property_spans", "provenance"])

  # RFC section 4.4: content is the whole symbol minus `hashes` and minus
  # spans — "did anything semantic change?". Provenance is semantic, but its
  # embedded *spans* are not: `Provenance.for_entity/3` anchors every
  # `declared` step with a full span, and letting that reach the digest would
  # make `hashes.content` change when a declaration merely moves down a file.
  # The payload therefore carries the provenance *steps* (stage / by /
  # inferred / note) with their spans stripped.
  @doc """
  Re-derives the `content` digest of an assembled symbol map (public so that
  tests and consumers can verify the span-independence property: shifting a
  symbol's `span`, `property_spans` or `provenance[].span` and re-running
  `remap_hashes/1` must not change it).
  """
  def content_digest(symbol), do: Canonical.digest(content_payload(symbol))

  defp content_payload(symbol) do
    symbol
    |> Map.drop(["hashes", "span", "property_spans"])
    |> Map.update("provenance", [], &strip_step_spans/1)
  end

  defp strip_step_spans(steps) when is_list(steps) do
    Enum.map(steps, &Map.drop(&1, ["span"]))
  end

  defp strip_step_spans(other), do: other

  # --- resource symbol --------------------------------------------------------

  @doc """
  The `resource` symbol: `%Ash.Info.Manifest.Resource{}`'s body plus the
  DSL-level facts Ash's runtime IR has no reason to carry (RFC section 3.1):
  `domain`, `data_layer`, `authorizers`.
  """
  @spec resource_symbol(Ash.Resource.t(), Fields.ctx()) :: {map(), [map()]}
  def resource_symbol(resource, ctx) do
    domain = Ash.Resource.Info.domain(resource)
    data_layer = Ash.DataLayer.data_layer(resource)

    struct_type = %{
      "kind" => "resource",
      "name" => short_name(resource),
      "module" => ctx.module_string,
      "resource_module" => ctx.module_string,
      "constraints" => %{}
    }

    body =
      %{
        "domain" => inspect_if_atom(domain),
        "data_layer" => inspect_if_atom(data_layer),
        "authorizers" => resource |> Ash.Resource.Info.authorizers() |> Enum.map(&inspect/1),
        "primary_key" =>
          resource
          |> Ash.Resource.Info.primary_key()
          |> List.wrap()
          |> Enum.map(&Atom.to_string/1),
        "embedded" => Ash.Resource.Info.embedded?(resource),
        "identities" => identities(resource),
        "multitenancy" => multitenancy(resource),
        "struct_type" => struct_type,
        "public" => true
      }

    symbol =
      %{
        "id" => symbol_id(ctx.module_string, [], "resource"),
        "kind" => "resource",
        "name" => short_name(resource),
        "dsl_path" => [],
        "span" => nil,
        "property_spans" => %{},
        "provenance" => [
          %{
            "stage" => "declared",
            "by" => nil,
            "note" => "module declaration"
          }
        ]
      }
      |> Map.merge(body)
      |> Map.put("id_stability", "named")
      |> finalize(nil)

    relation = %{
      "from" => symbol["id"],
      "to" => struct_type["module"],
      "kind" => "references_resource",
      "note" => "the loaded-record type this resource denotes"
    }

    {symbol, [relation]}
  end

  defp identities(resource) do
    case Ash.Resource.Info.identities(resource) do
      [] ->
        nil

      identities ->
        Map.new(identities, fn id ->
          {Atom.to_string(id.name), %{"keys" => Enum.map(id.keys, &Atom.to_string/1)}}
        end)
    end
  end

  defp multitenancy(resource) do
    case Ash.Resource.Info.multitenancy_strategy(resource) do
      nil ->
        nil

      strategy ->
        %{
          "strategy" => Atom.to_string(strategy),
          "attribute" =>
            case Ash.Resource.Info.multitenancy_attribute(resource) do
              nil -> nil
              attr -> Atom.to_string(attr)
            end,
          "global" => Ash.Resource.Info.multitenancy_global?(resource)
        }
    end
  end

  # --- section symbols ----------------------------------------------------------

  @doc """
  `section` symbols for top-level sections carrying options (e.g.
  `postgres do table "teams" end`), so a consumer can attribute section-level
  options without inventing a synthetic entity (RFC section 4.2).

  Option types are not emitted in v0: resolving a section option's type needs
  the owning extension's schema at hand, and an honest absence beats a guess.
  """
  @spec section_symbols(Fields.ctx()) :: [map()]
  def section_symbols(ctx) do
    config = ctx.module.spark_dsl_config()

    config
    |> Enum.flat_map(fn
      {[section], entry} when is_map(entry) -> section_symbol(section, entry, ctx)
      _ -> []
    end)
    |> Enum.sort_by(& &1["name"])
  end

  defp section_symbol(section, entry, ctx) do
    case Map.get(entry, :opts, []) do
      [] ->
        []

      opts ->
        section_anno = Map.get(entry, :section_anno)
        opts_anno = Map.get(entry, :opts_anno, [])
        path = [Atom.to_string(section)]

        symbol =
          build_symbol(
            "section",
            section,
            path,
            section_anno,
            opts_anno,
            ctx,
            %{
              "options" =>
                Map.new(opts, fn {key, value} ->
                  {Atom.to_string(key), %{"value_repr" => TypeTerms.bounded_inspect(value)}}
                end),
              "top_level" => false
            }
          )

        [symbol]
    end
  end

  # --- policy symbols -----------------------------------------------------------

  @doc """
  `policy` symbols, including bypasses (`policy_kind: "bypass"`) and field
  policies. Policies have no name, so ids embed the declaration ordinal within
  the section and carry `id_stability: "ordinal"` — policy order is
  semantically significant in Ash (RFC section 4.3).
  """
  @spec policy_symbols(Fields.ctx()) :: [map()]
  def policy_symbols(ctx) do
    policies =
      ctx.module
      |> Ash.Policy.Info.policies()
      |> Enum.with_index()
      |> Enum.map(fn {policy, ordinal} ->
        kind = if Map.get(policy, :bypass?, false), do: "bypass", else: "policy"
        policy_symbol(policy, ordinal, kind, ["policies"], ctx)
      end)

    field_policies =
      ctx.module
      |> Ash.Policy.Info.field_policies()
      |> Enum.with_index()
      |> Enum.map(fn {policy, ordinal} ->
        policy_symbol(policy, ordinal, "field_policy", ["field_policies"], ctx)
      end)

    policies ++ field_policies
  end

  defp policy_symbol(policy, ordinal, policy_kind, dsl_path, ctx) do
    anno = entity_anno(policy)

    body =
      %{
        "policy_kind" => policy_kind,
        "ordinal" => ordinal,
        "condition" => Enum.flat_map(condition_checks(policy), &check_term/1),
        "checks" => Enum.flat_map(policy_checks(policy), &check_term/1),
        "fields" => policy_fields(policy),
        "access_type" => atom_string(Map.get(policy, :access_type)),
        "error_message" => error_message(Map.get(policy, :error_message))
      }
      |> maybe_put("doc", Map.get(policy, :description))

    build_symbol("policy", nil, dsl_path, anno, nil, ctx, body)
    |> Map.put("ordinal", ordinal)
    |> finalize(nil)
  end

  defp entity_anno(%_{__spark_metadata__: _} = entity), do: Spark.Dsl.Entity.anno(entity)
  defp entity_anno(_), do: nil

  defp condition_checks(policy), do: List.wrap(Map.get(policy, :condition) || [])
  defp policy_checks(policy), do: List.wrap(Map.get(policy, :policies) || [])

  defp policy_fields(%Ash.Policy.FieldPolicy{} = policy) do
    Enum.map(List.wrap(Map.get(policy, :fields) || []), &to_string/1)
  end

  defp policy_fields(_), do: nil

  defp error_message(nil), do: nil

  defp error_message(message) when is_function(message) do
    # RFC section 8.1: function-valued error messages are never serialized.
    TypeTerms.dynamic_term("anonymous_function", message)
  end

  defp error_message(message) when is_binary(message), do: message
  defp error_message(other), do: TypeTerms.bounded_inspect(other)

  # A check is `%Ash.Policy.Check{check: {module, opts} | module | expr, type: decision}`
  # or, for policy conditions, a bare ref (`{module, opts}` | `module` | expression).
  # Every clause returns a list so callers can Enum.flat_map over mixed shapes.
  defp check_term(%Ash.Policy.Check{} = check) do
    {module, opts} =
      case Map.get(check, :check) do
        {module, opts} when is_atom(module) -> {module, opts}
        module when is_atom(module) -> {module, Map.get(check, :check_opts) || []}
        other -> {nil, other}
      end

    term =
      %{
        "decision" => Atom.to_string(check.type),
        "check_module" => check_module_string(module, Map.get(check, :check))
      }
      |> maybe_put("check_type", check_behaviour_string(module))

    term =
      if is_atom(module) and module != nil do
        Map.put(term, "opts_repr", plain_opts(opts))
      else
        Map.put(term, "opaque", TypeTerms.dynamic_term("ash_expression", Map.get(check, :check)))
      end

    [maybe_put(term, "span", Spans.from_anno(Spark.Dsl.Entity.anno(check), []))]
  end

  defp check_term({module, opts}) when is_atom(module) do
    [
      %{
        "decision" => "condition",
        "check_module" => inspect(module),
        "opts_repr" => plain_opts(opts)
      }
    ]
  end

  defp check_term(module) when is_atom(module) do
    [%{"decision" => "condition", "check_module" => inspect(module), "opts_repr" => %{}}]
  end

  defp check_term(expr) do
    [
      %{
        "decision" => "condition",
        "check_module" => "Ash.Expr",
        "opaque" => TypeTerms.dynamic_term("ash_expression", expr)
      }
    ]
  end

  defp check_module_string(nil, check_ref) when not is_atom(check_ref), do: "Ash.Expr"
  defp check_module_string(module, _ref) when is_atom(module), do: inspect(module)

  defp check_behaviour_string(nil), do: nil

  defp check_behaviour_string(module) when is_atom(module) do
    if Code.ensure_loaded?(module) == true and function_exported?(module, :type, 0) do
      case module.type() do
        type when is_atom(type) -> Atom.to_string(type)
        _ -> nil
      end
    else
      nil
    end
  end

  defp plain_opts(opts) when is_list(opts) do
    opts
    |> Map.new(fn {k, v} -> {to_string(key_name(k)), plain_value(v)} end)
  rescue
    _ -> %{}
  end

  defp plain_opts(_), do: %{}

  defp key_name(k) when is_atom(k), do: Atom.to_string(k)
  defp key_name(k) when is_binary(k), do: k
  defp key_name(k), do: inspect(k)

  # A single sanitizer for plain-data option values: TypeTerms.sanitize_plain/1
  # implements the RFC section 8 prohibitions (functions, pids, regexes,
  # structs, floats) and section 7.2's atom/float rendering. Keeping one copy
  # avoids the divergence that leaked raw Date/Decimal structs into
  # opts_repr.
  defp plain_value(value) when is_tuple(value) or is_struct(value),
    do: TypeTerms.bounded_inspect(value)

  defp plain_value(value), do: TypeTerms.sanitize_plain(value)

  # --- code interface symbols ---------------------------------------------------

  @doc """
  `code_interface_function` symbols for this module's `code_interface` block.

  One `define` entity generates several functions (`Ash.CodeInterface` derives
  them all); each variant becomes its own symbol rooted at the module that
  owns the generated function, with a `generated_code` provenance step and an
  `implements_action` relation back to the resource's action.
  """
  @spec code_interface_symbols(Fields.ctx()) :: {map(), [map()]}
  def code_interface_symbols(ctx) do
    ctx.module
    |> Spark.Dsl.Extension.get_entities([:code_interface])
    |> Enum.flat_map(fn interface ->
      action_name = Map.get(interface, :action) || interface.name
      action = Ash.Resource.Info.action(ctx.module, action_name)
      # Ash.CodeInterface derives positional args as get_by fields first, then
      # the interface's declared args (ash lib/ash/code_interface.ex,
      # arg_vars_function = filter_keys ++ interface.args).
      common_args =
        Enum.concat(
          List.wrap(Map.get(interface, :get_by) || Map.get(interface, :get_by_identity) || []),
          List.wrap(Map.get(interface, :args, []))
        )

      predicate? = interface.name |> to_string() |> String.ends_with?("?")

      functions =
        Map.get(interface, :functions) || [:subject, :can, :can?, :action, :action!]

      variants =
        Enum.flat_map(functions, fn
          :action ->
            [interface_symbol(ctx, interface, action, common_args, predicate?, :action)]

          :action! ->
            [interface_symbol(ctx, interface, action, common_args, predicate?, :action_bang)]

          :subject ->
            if Map.get(interface, :get?) do
              []
            else
              [interface_symbol(ctx, interface, action, common_args, predicate?, :subject)]
            end

          _other ->
            []
        end)

      Enum.map(variants, fn symbol ->
        relation = %{
          "from" => symbol["id"],
          "to" => symbol["action_ref"]["symbol"],
          "kind" => "implements_action",
          "note" => "code interface target"
        }

        {symbol, relation}
      end)
    end)
    |> Enum.unzip()
    |> case do
      {symbols, relations} ->
        {symbols, relations |> List.flatten() |> Enum.reject(&is_nil(&1["to"]))}
    end
  end

  defp interface_symbol(ctx, interface, action, common_args, predicate?, variant_kind) do
    # Function names are built as binaries throughout: RFC section 8.3 forbids
    # the emitter from minting atoms (String.to_atom on generated names), and
    # nothing downstream needs them as atoms.
    {function_name, arity, raising, variant} =
      case variant_kind do
        :action ->
          name =
            if predicate?,
              do: predicate_base(interface.name),
              else: Atom.to_string(interface.name)

          {name, length(common_args) + 2, false, "action"}

        :action_bang ->
          name =
            if predicate? do
              Atom.to_string(interface.name)
            else
              Atom.to_string(interface.name) <> "!"
            end

          {name, length(common_args) + 2, true, "action_bang"}

        :subject ->
          {subject_to_name(interface, action), length(common_args) + 2, false, "subject"}
      end

    body =
      %{
        "target_module" => ctx.module_string,
        "function_name" => function_name,
        "arity" => arity,
        "variant" => variant,
        "raising" => raising,
        "action_ref" => action_ref(ctx, interface, action),
        "positional_args" => positional_args(interface, action),
        "params" => params_slot(ctx, action),
        "opts" => opts_term()
      }
      |> maybe_put(
        "get_by",
        case Map.get(interface, :get_by) do
          nil -> nil
          names -> Enum.map(List.wrap(names), &Atom.to_string/1)
        end
      )
      |> success_error_terms(variant_kind, ctx, action)

    anno = Spark.Dsl.Entity.anno(interface)
    props = entity_props_anno(interface)
    base_chain = Provenance.for_entity(anno, ctx.module_file)

    # RFC section 4.3 roots code-interface ids at the owning module and embeds
    # the arity: ash:v0:<module>#code_interface/<function_name>/<arity>.
    id =
      symbol_id(
        ctx.module_string,
        ["code_interface"],
        function_name <> "/" <> Integer.to_string(arity)
      )

    build_symbol(
      "code_interface_function",
      function_name,
      ["code_interface"],
      anno,
      props,
      ctx,
      body
    )
    |> Map.put("id", id)
    |> Map.put(
      "provenance",
      Provenance.generated_code(base_chain, "Ash.CodeInterface", @interface_note)
    )
    |> finalize(nil)
  end

  defp predicate_base(name) do
    name |> to_string() |> String.trim_trailing("?")
  end

  # Ash.CodeInterface derives `#{subject}_to_#{name}` where the subject is
  # :query for reads and :changeset/:input for everything else.
  defp subject_to_name(interface, action) do
    subject =
      case action && action.type do
        :read -> "query"
        :update -> "changeset"
        :destroy -> "changeset"
        _ -> "input"
      end

    subject <> "_to_" <> Atom.to_string(interface.name)
  end

  defp action_ref(ctx, _interface, nil) do
    %{"resource" => ctx.module_string, "action" => nil, "symbol" => nil}
  end

  defp action_ref(ctx, _interface, action) do
    %{
      "resource" => ctx.module_string,
      "action" => Atom.to_string(action.name),
      "symbol" => symbol_id(ctx.module_string, ["actions"], Atom.to_string(action.name))
    }
  end

  defp positional_args(_interface, nil), do: []

  defp positional_args(interface, action) do
    (List.wrap(Map.get(interface, :get_by) || Map.get(interface, :get_by_identity) || []) ++
       List.wrap(Map.get(interface, :args, [])))
    |> Enum.map(fn name ->
      arg = Enum.find(action.arguments, &(&1.name == name))

      if arg do
        %{
          "name" => Atom.to_string(name),
          "optional" => not is_nil(arg.default) or arg.allow_nil?,
          "type" =>
            TypeTerms.typed_slot(
              Ash.Info.Manifest.Generator.TypeResolver.resolve(arg.type, arg.constraints || [])
            )
        }
      else
        %{
          "name" => Atom.to_string(name),
          "optional" => false,
          "type" => %{
            "accepted" => TypeTerms.dynamic_term("unconstrained", nil),
            "normalized" => TypeTerms.dynamic_term("unconstrained", nil)
          }
        }
      end
    end)
  end

  # The params argument is "whatever this action accepts" (RFC section 5.2's
  # type_ref-with-symbol case): the accepted term is the boundary union
  # (action input map, opts keyword, or omitted); the normalized term points
  # at the action symbol, resolved lazily like any cross-symbol reference.
  defp params_slot(ctx, action) do
    action_symbol =
      if action do
        symbol_id(ctx.module_string, ["actions"], Atom.to_string(action.name))
      end

    %{
      "accepted" => %{
        "kind" => "union",
        "name" => "Union",
        "module" => "Ash.Type.Union",
        "constraints" => %{},
        "members" => [
          %{
            "name" => "action_input",
            "type" => %{
              "kind" => "type_ref",
              "name" => "ActionInput",
              "symbol" => action_symbol,
              "constraints" => %{}
            }
          },
          %{
            "name" => "opts_form",
            "type" => %{
              "kind" => "keyword",
              "name" => "Keyword",
              "module" => "Ash.Type.Keyword",
              "constraints" => %{},
              "open" => true
            }
          },
          %{
            "name" => "omitted",
            "type" => %{"kind" => "literal", "name" => "Literal", "constraints" => %{}}
          }
        ]
      },
      "normalized" => %{
        "kind" => "type_ref",
        "name" => "ActionInput",
        "symbol" => action_symbol,
        "constraints" => %{}
      }
    }
  end

  defp opts_term do
    %{
      "kind" => "keyword",
      "name" => "Keyword",
      "module" => "Ash.Type.Keyword",
      "constraints" => %{},
      "open" => true,
      "fields" =>
        Enum.map([:actor, :tenant, :scope, :load, :tracer], fn name ->
          %{
            "name" => Atom.to_string(name),
            "type" => TypeTerms.dynamic_term("unconstrained", nil),
            "allow_nil" => false,
            "required" => false
          }
        end) ++
          [
            %{
              "name" => "authorize?",
              "type" => %{
                "kind" => "boolean",
                "name" => "Boolean",
                "module" => "Ash.Type.Boolean",
                "constraints" => %{}
              },
              "allow_nil" => false,
              "required" => false
            }
          ]
    }
  end

  # RFC section 5.3: the code-interface return mirrors the action's return —
  # routed through the same projection as the action symbol so a paginated or
  # list read documents `{:ok, page}` / `{:ok, [resource]}`, not
  # `{:ok, resource}`. Bang variants raise on error, so their success is the
  # bare `ok` value with the error arm carried by `raising: true`.
  #
  # Subject variants (`input_to_create/2` etc.) build and return the subject
  # itself — an `%Ash.ActionInput{}`, `%Ash.Changeset{}` or `%Ash.Query{}` —
  # never a result tuple; failures raise.
  defp success_error_terms(body, :action_bang, ctx, action) do
    body
    |> Map.put("success", Fields.return_ok_term(action, ctx))
    |> Map.put("error", TypeTerms.dynamic_term("raises_on_error", nil))
  end

  defp success_error_terms(body, :subject, ctx, action) do
    Map.put(body, "success", subject_term(action, ctx))
  end

  defp success_error_terms(body, variant, ctx, action) when variant in [:action] do
    Map.merge(body, %{
      "success" => %{
        "kind" => "tuple",
        "name" => "Tuple",
        "module" => "Ash.Type.Tuple",
        "constraints" => %{},
        "element_types" => [
          %{
            "name" => "tag",
            "type" => %{
              "kind" => "literal",
              "name" => "Literal",
              "value" => "ok",
              "constraints" => %{}
            },
            "allow_nil" => false
          },
          %{"name" => "value", "type" => Fields.return_ok_term(action, ctx), "allow_nil" => false}
        ]
      },
      "error" => %{
        "kind" => "tuple",
        "name" => "Tuple",
        "module" => "Ash.Type.Tuple",
        "constraints" => %{},
        "element_types" => [
          %{
            "name" => "tag",
            "type" => %{
              "kind" => "literal",
              "name" => "Literal",
              "value" => "error",
              "constraints" => %{}
            },
            "allow_nil" => false
          },
          %{"name" => "value", "type" => Fields.error_term(), "allow_nil" => false}
        ]
      }
    })
  end

  defp success_error_terms(body, _variant, _ctx, _action), do: body

  defp subject_term(action, _ctx) do
    module =
      case action && action.type do
        :read -> "Ash.Query"
        :update -> "Ash.Changeset"
        :destroy -> "Ash.Changeset"
        _ -> "Ash.ActionInput"
      end

    %{
      "kind" => "struct",
      "name" => module |> String.split(".") |> List.last(),
      "module" => "Ash.Type.Struct",
      "instance_of" => module,
      "constraints" => %{}
    }
  end

  @doc false
  def entity_props_anno(entity) do
    case Map.get(entity, :__spark_metadata__) do
      %Spark.Dsl.Entity.Meta{properties_anno: props} -> props
      _ -> nil
    end
  end

  defp short_name(module) when is_atom(module), do: module |> Module.split() |> List.last()
  defp short_name(other), do: to_string(other)

  defp inspect_if_atom(nil), do: nil
  defp inspect_if_atom(atom) when is_atom(atom), do: inspect(atom)
  defp inspect_if_atom(other), do: to_string(other)

  defp atom_string(nil), do: nil
  defp atom_string(atom) when is_atom(atom), do: Atom.to_string(atom)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
