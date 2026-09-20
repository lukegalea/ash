# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic.Fields do
  @moduledoc """
  Symbol builders for the field-shaped and input-shaped v0 symbol kinds:
  `attribute`, `calculation`, `aggregate`, `action`, `argument` and
  `relationship`.

  Every builder returns a string-keyed, JSON-ready symbol map with the base
  fields (id, kind, name, dsl_path, span, property_spans, provenance, hashes)
  already projected from the declaration's Spark annotations.
  """

  alias Ash.Info.Manifest.Generator.{OperatorResolver, ResourceBuilder, ResultNullability}
  alias Ash.Info.Manifest.Semantic.TypeTerms

  @type ctx :: %{
          module: atom(),
          module_string: String.t(),
          module_file: String.t() | nil,
          capabilities: Ash.Info.Manifest.FilterCapabilities.t() | nil,
          data_layer: atom() | nil,
          opts: keyword()
        }

  # --- attributes -----------------------------------------------------------

  @spec attribute_symbol(Ash.Resource.Attribute.t(), ctx()) :: map()
  def attribute_symbol(attr, ctx) do
    type =
      TypeTerms.typed_slot(
        Ash.Info.Manifest.Generator.TypeResolver.resolve(attr.type, attr.constraints || [])
      )

    filterable? = Map.get(attr, :filterable?, true)
    sensitive? = Map.get(attr, :sensitive?, false)

    body =
      %{
        "ash_type" => ash_type_string(attr.type),
        "field_kind" => "attribute",
        "type" => type,
        "allow_nil" => attr.allow_nil?,
        "primary_key" => attr.primary_key?,
        "writable" => attr.writable?,
        "generated" => Map.get(attr, :generated?, false),
        "filterable" => filterable?,
        "sortable" => Map.get(attr, :sortable?, true),
        "has_default" => not is_nil(attr.default),
        "select_by_default" => Map.get(attr, :select_by_default?, true),
        "default" => default_value(attr.default, sensitive?),
        "constraints" => constraints_term(attr.constraints, sensitive?)
      }
      |> put_public_and_sensitive(attr)
      |> put_filter_lists(filterable?, resolved_type(attr), ctx)

    # NOTE: every key must be in the body BEFORE build/7 — the digests are
    # computed there, and post-hoc mutation would make the stored content
    # hash unreproducible.
    build("attribute", attr.name, ["attributes"], attr, ctx, body)
  end

  # --- calculations ---------------------------------------------------------

  @spec calculation_symbol(Ash.Resource.Calculation.t(), ctx()) :: map()
  def calculation_symbol(calc, ctx) do
    {calc_kind, calc_module, expression_term} = calculation_implementation(calc)
    filterable? = Map.get(calc, :filterable?, true)
    type = Ash.Info.Manifest.Generator.TypeResolver.resolve(calc.type, calc.constraints || [])

    body =
      %{
        "calculation_kind" => calc_kind,
        "field_kind" => "calculation",
        "ash_type" => ash_type_string(calc.type),
        "type" => TypeTerms.typed_slot(type),
        "calculation_module" => calc_module,
        "expression" => expression_term,
        "argument_ids" => [],
        "load" => Enum.map(Map.get(calc, :load, []) || [], &Atom.to_string/1),
        "filterable" => filterable?,
        "sortable" => Map.get(calc, :sortable?, true),
        "allow_nil" => Map.get(calc, :allow_nil?, true),
        "writable" => false,
        "has_default" => false,
        "select_by_default" => Map.get(calc, :select_by_default?, true),
        "constraints" => TypeTerms.sanitize_constraints(calc.constraints)
      }
      |> put_public_and_sensitive(calc)
      |> put_filter_lists(filterable?, type, ctx)

    build("calculation", calc.name, ["calculations"], calc, ctx, body)
  end

  defp calculation_implementation(calc) do
    case calc.calculation do
      {Ash.Resource.Calculation.Expression, opts} ->
        {"expression", nil, TypeTerms.dynamic_term("ash_expression", Keyword.get(opts, :expr))}

      {module, opts} ->
        {"module", module_string(module),
         TypeTerms.dynamic_term("module_calculation", {module, opts})}

      module when is_atom(module) ->
        {"module", module_string(module), TypeTerms.dynamic_term("module_calculation", module)}
    end
  end

  # --- aggregates -----------------------------------------------------------

  @spec aggregate_symbol(Ash.Resource.Aggregate.t(), ctx()) :: map()
  def aggregate_symbol(agg, ctx) do
    {type_in, constraints} = ResourceBuilder.resolve_aggregate_type(ctx.module, agg)
    type = Ash.Info.Manifest.Generator.TypeResolver.resolve(type_in, constraints)
    filterable? = Map.get(agg, :filterable?, true)

    body =
      %{
        "field_kind" => "aggregate",
        "aggregate_kind" => Atom.to_string(agg.kind),
        "relationship_path" => Enum.map(agg.relationship_path || [], &Atom.to_string/1),
        "aggregate_field" => atom_string(agg.field),
        "ash_type" => ash_type_string(type_in),
        "type" => TypeTerms.typed_slot(type),
        "allow_nil" => ResultNullability.for_aggregate(agg),
        "filterable" => filterable?,
        "sortable" => Map.get(agg, :sortable?, true),
        "has_default" => false,
        "select_by_default" => Map.get(agg, :select_by_default?, true),
        "constraints" => TypeTerms.sanitize_constraints(constraints)
      }
      |> put_public_and_sensitive(agg)
      |> put_filter_lists(filterable?, type, ctx)

    build("aggregate", agg.name, ["aggregates"], agg, ctx, body)
  end

  # --- relationships --------------------------------------------------------

  @spec relationship_symbol(Ash.Resource.Relationship.t(), ctx()) :: {map(), [map()]}
  def relationship_symbol(rel, ctx) do
    {rel_type, cardinality} = relationship_shape(rel)

    body =
      %{
        "relationship_type" => Atom.to_string(rel_type),
        "cardinality" => Atom.to_string(cardinality),
        "destination" => module_string(rel.destination),
        "source_attribute" => atom_string(rel.source_attribute),
        "destination_attribute" => atom_string(rel.destination_attribute),
        "through" => module_string(Map.get(rel, :through)),
        "source_attribute_on_join_resource" =>
          atom_string(Map.get(rel, :source_attribute_on_join_resource)),
        "destination_attribute_on_join_resource" =>
          atom_string(Map.get(rel, :destination_attribute_on_join_resource)),
        "allow_nil" => Map.get(rel, :allow_nil?, true),
        "defines_attribute" => defines_attribute(rel, ctx),
        "type" => relationship_typed_slot(rel),
        "filterable" => Map.get(rel, :filterable?, true),
        "sortable" => Map.get(rel, :sortable?, true)
      }
      |> put_public_and_sensitive(rel)

    symbol = build("relationship", rel.name, ["relationships"], rel, ctx, body)
    {symbol, []}
  end

  defp relationship_shape(%Ash.Resource.Relationships.HasMany{}), do: {:has_many, :many}
  defp relationship_shape(%Ash.Resource.Relationships.ManyToMany{}), do: {:many_to_many, :many}
  defp relationship_shape(%Ash.Resource.Relationships.HasOne{}), do: {:has_one, :one}
  defp relationship_shape(%Ash.Resource.Relationships.BelongsTo{}), do: {:belongs_to, :one}
  defp relationship_shape(rel), do: {rel.type, rel.cardinality || :one}

  defp relationship_typed_slot(rel) do
    destination = destination_term(rel)

    case cardinality_of(rel) do
      :one ->
        %{
          "accepted" => %{
            "kind" => "union",
            "name" => "Union",
            "module" => "Ash.Type.Union",
            "constraints" => %{},
            "members" => [
              %{"name" => "record", "type" => destination},
              %{
                "name" => "nested_input",
                "type" => %{
                  "kind" => "map",
                  "name" => "Map",
                  "module" => "Ash.Type.Map",
                  "constraints" => %{},
                  "open" => true
                }
              }
            ]
          },
          "normalized" => Map.put(destination, "allow_nil", Map.get(rel, :allow_nil?, true))
        }

      :many ->
        item = %{
          "kind" => "array",
          "name" => "Array",
          "constraints" => %{},
          "item_type" => destination
        }

        %{
          "accepted" => %{
            "kind" => "array",
            "name" => "Array",
            "constraints" => %{},
            "item_type" => %{
              "kind" => "union",
              "name" => "Union",
              "module" => "Ash.Type.Union",
              "constraints" => %{},
              "members" => [
                %{"name" => "record", "type" => destination},
                %{
                  "name" => "nested_input",
                  "type" => %{
                    "kind" => "map",
                    "name" => "Map",
                    "module" => "Ash.Type.Map",
                    "constraints" => %{},
                    "open" => true
                  }
                }
              ]
            }
          },
          "normalized" => item
        }
    end
  end

  defp cardinality_of(rel) do
    if rel.cardinality == :many, do: :many, else: :one
  end

  defp destination_term(rel) do
    %{
      "kind" => "resource",
      "name" => destination_name(rel.destination),
      "module" => module_string(rel.destination),
      "resource_module" => module_string(rel.destination)
    }
  end

  defp destination_name(destination) when is_atom(destination) do
    destination |> Module.split() |> List.last()
  end

  defp destination_name(_), do: nil

  defp defines_attribute(%Ash.Resource.Relationships.BelongsTo{} = rel, ctx) do
    name = rel.source_attribute

    if name && Ash.Resource.Info.attribute(ctx.module, name) do
      symbol_id(ctx.module_string, ["attributes"], Atom.to_string(name))
    else
      nil
    end
  end

  defp defines_attribute(_rel, _ctx), do: nil

  # --- actions + arguments --------------------------------------------------

  @spec action_symbols(Ash.Resource.Actions.action(), ctx()) :: [map()]
  def action_symbols(action, ctx) do
    # Entities without their own annotation (e.g. produced from
    # `defaults [...]`) can still be credited to the module when the
    # *section* carries this file's annotation.
    ctx =
      if is_nil(Spark.Dsl.Entity.anno(action)) and
           not is_nil(Spark.Dsl.Extension.get_section_anno(ctx.module, [:actions])) do
        %{ctx | opts: Keyword.put(ctx.opts, :section_declared?, true)}
      else
        ctx
      end

    body =
      %{
        "action_type" => Atom.to_string(action.type),
        "primary" => Map.get(action, :primary?, false),
        "get" => Map.get(action, :get?, false),
        "metadata" => metadata_terms(action),
        "accept" => accept_names(action),
        "argument_ids" => Enum.map(arguments(action, ctx), & &1["id"]),
        "accepted_input" => accepted_input(action, ctx),
        "normalized_input" => normalized_input(action, ctx),
        "required_inputs" => required_inputs(action, ctx),
        "returns" => returns(action, ctx),
        "pagination" => pagination(action),
        "transaction" => Map.get(action, :transaction?, true)
      }
      |> put_public_and_sensitive(action)
      |> maybe_put_body("requires_atomic", Map.get(action, :require_atomic?))

    action_symbol = build("action", action.name, ["actions"], action, ctx, body)

    [action_symbol | arguments(action, ctx)]
  end

  defp arguments(action, ctx) do
    args =
      if Keyword.get(ctx.opts, :include_private_arguments?, false) do
        action.arguments
      else
        Enum.filter(action.arguments, & &1.public?)
      end

    Enum.map(args, fn arg ->
      sensitive? = Map.get(arg, :sensitive?, false)

      body =
        %{
          "ash_type" => ash_type_string(arg.type),
          "type" =>
            TypeTerms.typed_slot(
              Ash.Info.Manifest.Generator.TypeResolver.resolve(arg.type, arg.constraints || [])
            ),
          "allow_nil" => arg.allow_nil?,
          "default" => default_value(arg.default, sensitive?),
          "constraints" => constraints_term(arg.constraints, sensitive?),
          "action_id" => symbol_id(ctx.module_string, ["actions"], Atom.to_string(action.name)),
          "required" => not arg.allow_nil? and is_nil(arg.default),
          "has_default" => not is_nil(arg.default)
        }
        |> put_public_and_sensitive(arg)

      build(
        "argument",
        arg.name,
        ["actions", Atom.to_string(action.name), "arguments"],
        arg,
        ctx,
        body
      )
    end)
  end

  defp accept_names(action) do
    case Map.get(action, :accept) do
      names when is_list(names) -> Enum.map(names, &Atom.to_string/1)
      _ -> nil
    end
  end

  defp metadata_terms(action) do
    Enum.map(Map.get(action, :metadata, []) || [], fn meta ->
      %{
        "name" => Atom.to_string(meta.name),
        "type" =>
          TypeTerms.to_term(
            Ash.Info.Manifest.Generator.TypeResolver.resolve(meta.type, meta.constraints || [])
          ),
        "allow_nil" => Map.get(meta, :allow_nil?, true),
        "description" => Map.get(meta, :description)
      }
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()
    end)
  end

  # The accepted contract: an open map whose keys carry both the atom and the
  # string form of every accepted input key (the persisted {:action_inputs, _}
  # MapSet holds both forms — RFC section 5.3), with pre-cast value types.
  defp accepted_input(action, ctx) do
    %{
      "kind" => "map",
      "name" => "Map",
      "module" => "Ash.Type.Map",
      "constraints" => %{
        "string_keys_accepted" => true,
        "source" =>
          "persisted {:action_inputs, #{Atom.to_string(action.name)}} holds both the atom and the string form of every key"
      },
      "open" => true,
      "fields" => input_fields(action, ctx, :accepted)
    }
  end

  # The normalized contract: a closed map, atom keys, post-cast types,
  # defaults applied.
  defp normalized_input(action, ctx) do
    %{
      "kind" => "map",
      "name" => "Map",
      "module" => "Ash.Type.Map",
      "constraints" => %{},
      "open" => false,
      "fields" => input_fields(action, ctx, :normalized)
    }
  end

  defp input_fields(action, ctx, contract) do
    accepted_attribute_inputs(action, ctx, contract) ++
      argument_inputs(action, ctx, contract)
  end

  defp accepted_attribute_inputs(action, ctx, contract) do
    names = accept_names(action) || []

    Enum.flat_map(names, fn name ->
      case Ash.Resource.Info.attribute(ctx.module, name) do
        nil ->
          []

        attr ->
          type =
            Ash.Info.Manifest.Generator.TypeResolver.resolve(attr.type, attr.constraints || [])

          {allow_nil?, required?} =
            accepted_attribute_presence(action, attr, name)

          [
            input_descriptor(name, attr, type, contract, allow_nil?, required?)
          ]
      end
    end)
  end

  defp accepted_attribute_presence(action, attr, name) do
    require_attributes = Map.get(action, :require_attributes, []) || []
    allow_nil_input = Map.get(action, :allow_nil_input, []) || []

    allow_nil? =
      cond do
        name in allow_nil_input -> true
        name in require_attributes -> false
        true -> attr.allow_nil?
      end

    required? =
      cond do
        name in allow_nil_input -> false
        name in require_attributes -> true
        action.type == :create -> not attr.allow_nil? and is_nil(attr.default)
        true -> false
      end

    {allow_nil?, required?}
  end

  defp argument_inputs(action, ctx, contract) do
    action.arguments
    |> Enum.filter(&(Keyword.get(ctx.opts, :include_private_arguments?, false) || &1.public?))
    |> Enum.map(fn arg ->
      type =
        Ash.Info.Manifest.Generator.TypeResolver.resolve(arg.type, arg.constraints || [])

      required? = not arg.allow_nil? and is_nil(arg.default)

      input_descriptor(Atom.to_string(arg.name), arg, type, contract, arg.allow_nil?, required?)
    end)
  end

  defp input_descriptor(name, entity, resolved_type, contract, allow_nil?, required?) do
    base_type =
      if contract == :accepted do
        TypeTerms.accepted_term(TypeTerms.to_term(resolved_type))
      else
        TypeTerms.to_term(resolved_type)
      end

    %{
      "name" => to_string(name),
      "name_repr" => if(contract == :accepted, do: "atom_or_string", else: "atom"),
      "type" => base_type,
      "allow_nil" => allow_nil?,
      "required" => required?
    }
    |> maybe_put_body("description", Map.get(entity, :description))
  end

  defp required_inputs(action, ctx) do
    case Spark.Dsl.Extension.get_persisted(ctx.module, {:attributes_to_require, action.name}) do
      attrs when is_list(attrs) ->
        attrs
        |> Enum.filter(&is_nil(&1.default))
        |> Enum.map(&Atom.to_string(&1.name))

      _ ->
        []
    end
  end

  @doc """
  The `ok` arm of an action's return, shared with the code-interface
  projection (RFC section 5.3): the resource struct (create/update), an
  array of it or a `page` (read — a non-`get?` read returns a list, not a
  record), `:ok`-only for destroy, or the declared generic-action return.
  """
  @spec return_ok_term(Ash.Resource.Actions.action(), ctx()) :: map()
  def return_ok_term(action, ctx) do
    case action.type do
      :create ->
        resource_term(ctx)

      :update ->
        resource_term(ctx)

      :destroy ->
        %{"kind" => "literal", "name" => "Literal", "value" => "ok"}

      :read ->
        if pagination(action) do
          %{
            "kind" => "page",
            "name" => "Page",
            "item_type" => resource_term(ctx),
            "strategies" => page_strategies(action)
          }
        else
          %{
            "kind" => "array",
            "name" => "Array",
            "constraints" => %{},
            "item_type" => resource_term(ctx)
          }
        end

      :action ->
        case Map.get(action, :returns) do
          nil ->
            TypeTerms.dynamic_term("unconstrained", nil)

          return_type ->
            TypeTerms.to_term(
              Ash.Info.Manifest.Generator.TypeResolver.resolve(
                return_type,
                Map.get(action, :constraints) || []
              )
            )
        end
    end
  end

  @doc """
  The `error` arm shared by action returns and code interfaces.

  Actions can fail with more than `Ash.Error.Invalid` — authorization
  failures (`Ash.Error.Forbidden`), framework and unknown errors, and
  not-found on reads all surface as different error classes. A consumer
  branching on a single declared error type would mishandle a forbidden, so
  the arm is a union over the classes an action can actually return.
  """
  @spec error_term() :: map()
  def error_term do
    error_classes = [
      {"Invalid", "Ash.Error.Invalid"},
      {"Forbidden", "Ash.Error.Forbidden"},
      {"Framework", "Ash.Error.Framework"},
      {"Unknown", "Ash.Error.Unknown"},
      {"NotFound", "Ash.Error.Query.NotFound"}
    ]

    %{
      "kind" => "union",
      "name" => "Union",
      "module" => "Ash.Type.Union",
      "constraints" => %{"error_classes" => true},
      "members" =>
        Enum.map(error_classes, fn {name, module} ->
          %{
            "name" => name,
            "type" => %{
              "kind" => "struct",
              "name" => name,
              "module" => "Ash.Type.Struct",
              "instance_of" => module,
              "constraints" => %{}
            }
          }
        end)
    }
  end

  defp returns(action, ctx) do
    %{
      "kind" => "result",
      "name" => "Result",
      "ok" => return_ok_term(action, ctx),
      "error" => error_term()
    }
  end

  defp resource_term(ctx) do
    %{
      "kind" => "resource",
      "name" => destination_name(ctx.module),
      "module" => ctx.module_string,
      "resource_module" => ctx.module_string
    }
  end

  defp page_strategies(action) do
    page = Map.get(action, :pagination)
    strategies = [] ++ if(Map.get(page, :offset?, false), do: ["offset"], else: [])
    strategies = strategies ++ if(Map.get(page, :keyset?, false), do: ["keyset"], else: [])
    strategies
  end

  defp pagination(action) do
    case Map.get(action, :pagination) do
      %{} = page ->
        %{
          "offset" => Map.get(page, :offset?, false),
          "keyset" => Map.get(page, :keyset?, false),
          "required" => Map.get(page, :required?, false),
          "countable" => countable(Map.get(page, :countable, false)),
          "default_limit" => Map.get(page, :default_limit),
          "max_page_size" => Map.get(page, :max_page_size)
        }

      _ ->
        nil
    end
  end

  defp countable(true), do: true
  defp countable(false), do: false
  defp countable(:by_default), do: "by_default"
  defp countable(_), do: nil

  # --- shared helpers ---------------------------------------------------------

  @doc false
  def build(kind, name, dsl_path, entity, ctx, body) do
    anno =
      case entity do
        %{__spark_metadata__: _} -> Spark.Dsl.Entity.anno(entity)
        _ -> nil
      end

    Ash.Info.Manifest.Semantic.Symbols.build_symbol(
      kind,
      name,
      dsl_path,
      anno,
      Ash.Info.Manifest.Semantic.Symbols.entity_props_anno(entity),
      ctx,
      body
    )
  end

  defp put_public_and_sensitive(body, entity) do
    body
    |> maybe_put_body("public", Map.get(entity, :public?))
    |> maybe_put_body("sensitive", Map.get(entity, :sensitive?, false))
    |> maybe_put_body("doc", Map.get(entity, :description))
  end

  @doc """
  The RFC section 8.7 redaction marker: for a `sensitive?: true` slot, the
  type is emitted but the default and any literal are replaced with this
  dynamic term. No `value_repr`, no literal — the value must appear nowhere
  in the document.
  """
  @spec redacted_sensitive() :: map()
  def redacted_sensitive do
    %{"kind" => "dynamic", "name" => "Dynamic", "reason" => "redacted_sensitive"}
  end

  defp put_filter_lists(body, filterable?, type, ctx) do
    if filterable? && ctx.capabilities do
      {operators, functions} = OperatorResolver.resolve(type, ctx.capabilities, ctx.data_layer)
      custom = OperatorResolver.resolve_custom_expressions(type, ctx.capabilities)

      body
      |> Map.put("filter_operators", applicable_list(operators))
      |> Map.put("filter_functions", applicable_list(functions))
      |> Map.put("filter_custom_expressions", applicable_list(custom))
    else
      body
      |> Map.put("filter_operators", nil)
      |> Map.put("filter_functions", nil)
      |> Map.put("filter_custom_expressions", nil)
    end
  end

  defp applicable_list(nil), do: nil

  defp applicable_list(list) when is_list(list) do
    Enum.map(list, fn item ->
      %{"name" => Atom.to_string(item.name), "rhs" => rhs(item.rhs)}
    end)
  end

  defp rhs(:same), do: "same"
  defp rhs(:any), do: "any"
  defp rhs({:concrete, ref}) when is_atom(ref), do: %{"concrete" => module_string(ref)}
  defp rhs({:array, inner}), do: %{"array" => rhs(inner)}
  defp rhs(_), do: "any"

  defp resolved_type(attr) do
    Ash.Info.Manifest.Generator.TypeResolver.resolve(attr.type, attr.constraints || [])
  end

  # RFC section 8.7: a sensitive? slot is value-redacted — the type is
  # emitted, the default (and any literal) is replaced with the
  # redacted_sensitive dynamic term.
  defp default_value(_default, true) do
    %{"type" => redacted_sensitive()}
  end

  defp default_value(nil, false), do: nil

  defp default_value(default, false) when is_function(default) do
    # RFC section 8.1: a captured function default is never serialized as a
    # value; it is a dynamic term with a span pointing at the source.
    %{"type" => TypeTerms.dynamic_term("anonymous_function", default)}
  end

  defp default_value(default, false) do
    %{
      "value_repr" => TypeTerms.bounded_inspect(default),
      "type" => literal_term(default)
    }
  end

  # Constraints of a sensitive slot are redacted too: their values can carry
  # the secret (e.g. a generated default or a match against it).
  defp constraints_term(_constraints, true) do
    %{"redacted" => redacted_sensitive()}
  end

  defp constraints_term(constraints, false) do
    TypeTerms.sanitize_constraints(constraints)
  end

  # Literal values are rendered so that both the document (Jason) and the
  # canonical hasher agree, and so that nothing prohibited by RFC section 8
  # survives: structs, tuples, lists and floats become their Elixir source
  # string. Only JSON-native scalars keep their JSON value.
  defp literal_term(value) when is_float(value) do
    # RFC section 7.2 rule 4: floats carry their Elixir source string.
    %{"kind" => "literal", "name" => "Literal", "value" => inspect(value)}
  end

  defp literal_term(value) when is_atom(value) and not is_boolean(value) do
    %{"kind" => "literal", "name" => "Literal", "value" => Atom.to_string(value)}
  end

  defp literal_term(value) when is_binary(value) or is_integer(value) or is_boolean(value) do
    %{"kind" => "literal", "name" => "Literal", "value" => value}
  end

  defp literal_term(value) do
    # Structs (Decimal, Date, ...), tuples, lists: RFC section 8.6 forbids
    # opaque struct internals — carry the Elixir source representation.
    %{"kind" => "literal", "name" => "Literal", "value" => TypeTerms.bounded_inspect(value)}
  end

  defp ash_type_string(type) when is_atom(type) and not is_boolean(type) do
    case Ash.Type.get_type(type) do
      canonical when is_atom(canonical) -> module_string(canonical)
      other -> to_string(other)
    end
  end

  # The schema types `ash_type` as a string (module name or atom shorthand).
  # Array types render in their source form.
  defp ash_type_string({:array, inner}), do: "{:array, " <> ash_type_string(inner) <> "}"
  defp ash_type_string(other), do: TypeTerms.bounded_inspect(other)

  defp module_string(nil), do: nil
  defp module_string(module) when is_atom(module), do: inspect(module)

  defp atom_string(nil), do: nil
  defp atom_string(atom) when is_atom(atom), do: Atom.to_string(atom)

  defp symbol_id(module_string, dsl_path, name) do
    Ash.Info.Manifest.Semantic.Symbols.symbol_id(module_string, dsl_path, name)
  end

  defp maybe_put_body(map, _key, nil), do: map
  defp maybe_put_body(map, key, value), do: Map.put(map, key, value)
end
