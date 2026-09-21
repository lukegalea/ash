# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.CodeInterface.SpecGenerator do
  @moduledoc """
  Compile-time generation of `@type`/`@spec` declarations for code interface functions.

  Disabled by default. Enable with:

  ```
  config :ash, :generate_interface_specs, true
  ```

  When enabled, the host module that receives the generated interface functions
  (the resource, or the domain, or a generated interface namespace module) also
  receives:

  1. A **named input type** per action interface, documenting the *accepted*
     (pre-cast) input surface, e.g.

  ```
  @type create_post_input :: %{
          required(:title) => String.t(),
          optional(:body) => String.t()
        }
  ```

  2. An `@spec` for every generated function — `action/…`, `action!/…`,
     `subject_to_action/…`, `can_action/…` and `can_action?/…` — with arities
     matching the generated definitions, and return types shaped
     `{:ok, value} | {:error, Ash.Error.t()}` (bang variants return the bare
     success type, since they raise instead of returning errors).

  The input type documents the *accepted* contract (see the semantic-manifest
  RFC §5.3, "accepted vs normalized"): the surface a caller may pass, before
  Ash's casting, defaults and normalization. The *normalized* contract (what
  changes/validations/preparations observe: post-cast, with defaults applied,
  string keys rewritten to atoms) is narrower. In particular:

   * map keys are shown in canonical atom form; the runtime also accepts and
     normalizes string keys
   * enum-ish values are shown as atom literals; string forms are accepted and
     normalized at runtime
   * datetime-ish types are shown as canonical Elixir structs; ISO8601 strings
     are accepted and normalized at runtime
   * accepted `belongs_to` foreign-key inputs (e.g. `requested_role_id`) are
     included, typed after the FK attribute the relationship defines

  Specs are intentionally not narrowed below what the runtime accepts beyond
  the documented caveats (the RFC's soundness rule: never narrow): where the
  accepted surface is a broad dynamic value, `term()` is emitted.
  """

  alias Ash.Info.Manifest.Generator.TypeResolver

  @doc """
  Whether generated interface specs are enabled. Read at macro-expansion time
  (the flag must be set before the resource/domain module is compiled).
  """
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:ash, :generate_interface_specs, false)

  @doc false
  # Emits specs for a resource's interfaces into the current module. Called from
  # `Ash.Resource.handle_before_compile/1` (with `definitions` nil: all host-level
  # interfaces of the resource) and from namespace interface modules created by
  # `Ash.CodeInterface.create_namespace_modules/5` (with `definitions` being that
  # namespace's interface definitions).
  defmacro generate_resource_interface_specs(resource, definitions \\ nil) do
    if enabled?() do
      env = __CALLER__
      resource = eval!(resource, env)
      definitions = eval_optional(definitions, env)

      {:__block__, [], resource_declarations(resource, definitions, env)}
    else
      quote do
        :ok
      end
    end
  end

  @doc false
  # Emits specs for every resource reference's host-level interfaces into the
  # current (domain) module. Called from `Ash.Domain.handle_before_compile/1`,
  # once, outside any loop (emitted statements would otherwise re-execute per
  # iteration).
  defmacro generate_domain_interface_specs(domain) do
    if enabled?() do
      env = __CALLER__
      domain = eval!(domain, env)

      {:__block__, [], domain_declarations(domain, env)}
    else
      quote do
        :ok
      end
    end
  end

  # ─── entry points ──────────────────────────────────────────────────────────

  # Implicit: gather all of the resource's interfaces and keep the host-level
  # ones (namespace nil after default resolution), matching how
  # `Ash.Resource.handle_before_compile/1` splits definitions.
  defp resource_declarations(resource, nil, _env) do
    definitions =
      Ash.Resource.Info.interfaces(resource) ++
        Ash.Resource.Info.calculation_interfaces(resource)

    default_namespace = Ash.Resource.Info.code_interface_namespace(resource)

    {host_definitions, _by_namespace} =
      Ash.CodeInterface.split_definitions_by_namespace(
        List.wrap(definitions),
        resource,
        default_namespace
      )

    do_resource_declarations(resource, host_definitions)
  end

  # Explicit: the given definitions belong to this host as-is (namespace
  # interface modules).
  defp resource_declarations(resource, definitions, _env) do
    do_resource_declarations(resource, List.wrap(definitions))
  end

  defp do_resource_declarations(resource, host_definitions) do
    {decls, _used} =
      Enum.map_reduce(host_definitions, MapSet.new(), fn definition, used ->
        declarations(resource, definition, used)
      end)

    List.flatten(decls)
  rescue
    e ->
      warn(
        resource,
        "could not generate interface specs: #{Exception.format(:error, e, __STACKTRACE__)}"
      )

      []
  end

  defp domain_declarations(domain, _env) do
    {decls, _used} =
      domain
      |> Ash.Domain.Info.resource_references()
      |> Enum.map_reduce(MapSet.new(), fn reference, used ->
        {host_definitions, _by_namespace} =
          Ash.CodeInterface.split_definitions_by_namespace(
            List.wrap(reference.definitions),
            domain,
            reference.namespace
          )

        Enum.map_reduce(host_definitions, used, fn definition, used ->
          declarations(reference.resource, definition, used)
        end)
      end)

    List.flatten(decls)
  rescue
    e ->
      warn(
        domain,
        "could not generate interface specs: #{Exception.format(:error, e, __STACKTRACE__)}"
      )

      []
  end

  # ─── action interfaces ─────────────────────────────────────────────────────

  defp declarations(resource, %Ash.Resource.Interface{} = interface, used) do
    action =
      resource
      |> Ash.Resource.Info.actions()
      |> Enum.find(&(&1.name == (interface.action || interface.name)))

    if action do
      interface =
        if Map.get(action, :get?) do
          %{interface | get?: true}
        else
          interface
        end

      filter_keys =
        cond do
          action.type not in [:read, :update, :destroy] ->
            []

          interface.get_by_identity ->
            case Ash.Resource.Info.identity(resource, interface.get_by_identity) do
              nil -> []
              identity -> identity.keys
            end

          interface.get_by ->
            interface.get_by

          true ->
            []
        end

      positional = filter_keys ++ (interface.args || [])
      positional_types = Enum.map(positional, &positional_type(resource, action, interface, &1))

      has_record_arg? = action.type in [:update, :destroy] and interface.require_reference?
      subject_arg = if has_record_arg?, do: [record_arg_type()], else: []

      {type_name, used} = input_type_name(interface.name, resource, used)

      {input_ref, type_decls} =
        input_type_decl(resource, action, interface, filter_keys, type_name)

      predicate? = interface.name |> to_string() |> String.ends_with?("?")

      {action_fn, bang_fn} =
        if predicate? do
          base = interface.name |> to_string() |> String.trim_trailing("?") |> String.to_atom()
          {base, interface.name}
        else
          {interface.name, :"#{interface.name}!"}
        end

      {can_fn, can_question_fn} =
        if predicate? do
          {:"can_#{action_fn}", :"can_#{bang_fn}"}
        else
          {:"can_#{interface.name}", :"can_#{interface.name}?"}
        end

      params_type = params_type(action.type, input_ref)
      opts_type = quote(do: keyword() | nil)
      action_args = subject_arg ++ positional_types ++ [params_type, opts_type]
      common_args = subject_arg ++ positional_types

      subject_name =
        case action.type do
          :create -> :changeset
          :update -> :changeset
          :destroy -> :changeset
          :read -> :query
          :action -> :input
        end

      can_args =
        [quote(do: term())] ++
          common_args ++ [params_type(action.type, input_ref), quote(do: keyword())]

      specs =
        maybe_spec(interface, :action, action_fn, action_args, fn ->
          return_type(action, interface, false)
        end) ++
          maybe_spec(interface, :action!, bang_fn, action_args, fn ->
            return_type(action, interface, true)
          end) ++
          maybe_spec(
            interface,
            :subject,
            :"#{subject_name}_to_#{interface.name}",
            common_args ++ [params_type(action.type, input_ref), quote(do: keyword())],
            fn -> subject_return_type(action.type) end
          ) ++
          maybe_spec(interface, :can, can_fn, can_args, fn ->
            quote do
              {:ok, boolean()} | {:error, Ash.Error.t()}
            end
          end) ++
          maybe_spec(interface, :can?, can_question_fn, can_args, fn ->
            quote(do: boolean())
          end)

      {type_decls ++ specs, used}
    else
      {[], used}
    end
  rescue
    e ->
      warn(
        resource,
        "could not generate specs for interface #{inspect(interface.name)}: #{Exception.format(:error, e, __STACKTRACE__)}"
      )

      {[], used}
  end

  # ─── calculation interfaces ────────────────────────────────────────────────

  defp declarations(resource, %Ash.Resource.CalculationInterface{} = interface, used) do
    calculation =
      resource
      |> Ash.Resource.Info.calculations()
      |> Enum.find(&(&1.name == interface.calculation))

    if calculation do
      args = interface.args || []
      positional_types = Enum.map(args, &calc_arg_type(resource, calculation, interface, &1))
      safe_args = positional_types ++ [quote(do: keyword())]

      {safe_name, bang_name} = Ash.CodeInterface.resolve_calc_method_names(interface.name)
      return = to_spec_type(calculation.type, calculation.constraints || [])

      specs = [
        spec_ast(safe_name, safe_args, fn ->
          quote do
            {:ok, unquote(return)} | {:error, Ash.Error.t()}
          end
        end),
        spec_ast(bang_name, safe_args, fn -> return end)
      ]

      {specs, used}
    else
      {[], used}
    end
  rescue
    e ->
      warn(
        resource,
        "could not generate specs for calculation interface #{inspect(interface.name)}: #{Exception.format(:error, e, __STACKTRACE__)}"
      )

      {[], used}
  end

  # ─── named input type ──────────────────────────────────────────────────────

  defp input_type_name(interface_name, resource, used) do
    base =
      interface_name
      |> to_string()
      |> String.trim_trailing("?")
      |> String.to_atom()
      |> then(&:"#{&1}_input")

    candidate = unique_type_name(base, resource, used, 0)

    {candidate, MapSet.put(used, candidate)}
  end

  defp unique_type_name(base, resource, used, attempt) do
    candidate =
      if attempt == 0 do
        base
      else
        suffix =
          if attempt == 1 do
            "_#{short_name(resource)}"
          else
            "_#{short_name(resource)}#{attempt}"
          end

        :"#{base}#{suffix}"
      end

    if MapSet.member?(used, candidate) do
      unique_type_name(base, resource, used, attempt + 1)
    else
      candidate
    end
  end

  defp input_type_decl(resource, action, interface, filter_keys, type_name) do
    entries = input_entries(resource, action, interface, filter_keys)

    map_ast =
      {:%{}, [],
       Enum.map(entries, fn {name, required?, type} ->
         marker = if required?, do: :required, else: :optional
         {{marker, [], [name]}, type}
       end)}

    positional_note =
      case Ash.CodeInterface.without_optional(interface.args || []) do
        [] ->
          ""

        names ->
          " Positional arguments (#{Enum.join(names, ", ")}) are passed positionally, not via this map."
      end

    typedoc =
      "Accepted (pre-cast) inputs for the `#{interface.name}` interface (action `#{action.name}` " <>
        "on `#{inspect(resource)}`). Required keys must be present; optional keys may be omitted. " <>
        "This is the *accepted* contract: values are cast by Ash at runtime (string keys and " <>
        "string forms of atom/ISO8601 values are accepted and normalized), so the *normalized* " <>
        "contract observed by changes, validations and preparations is narrower." <>
        positional_note

    decl =
      quote do
        @typedoc unquote(typedoc)
        @type unquote({type_name, [], []}) :: unquote(map_ast)
      end

    input_ref = {type_name, [], []}
    {input_ref, [decl]}
  end

  defp input_entries(resource, action, interface, filter_keys) do
    positional =
      MapSet.new(Ash.CodeInterface.without_optional(interface.args || []) ++ filter_keys)

    excluded = MapSet.new(interface.exclude_inputs || [])

    attribute_entries =
      action_accept(resource, action)
      |> List.wrap()
      |> Enum.flat_map(fn name ->
        case accepted_attribute(resource, name) do
          nil ->
            []

          attribute ->
            [
              {attribute.name, attribute_required?(action, attribute),
               to_spec_type(attribute.type, attribute.constraints || [])}
            ]
        end
      end)

    argument_entries =
      action.arguments
      |> Enum.filter(&Map.get(&1, :public?, true))
      |> Enum.map(fn argument ->
        {argument.name, not argument.allow_nil? and is_nil(argument.default),
         to_spec_type(argument.type, argument.constraints || [])}
      end)

    custom_entries =
      (interface.custom_inputs || [])
      |> Enum.map(fn custom_input ->
        {custom_input.name, not Map.get(custom_input, :allow_nil?, true),
         to_spec_type(custom_input.type, custom_input.constraints || [])}
      end)

    (attribute_entries ++ argument_entries ++ custom_entries)
    |> Enum.reject(fn {name, _, _} -> MapSet.member?(positional, name) end)
    |> Enum.reject(fn {name, _, _} -> MapSet.member?(excluded, name) end)
    |> Enum.uniq_by(fn {name, _, _} -> name end)
  end

  # Resolves an accepted input name to its attribute definition. Beyond real
  # attributes, this covers the foreign-key attributes of `belongs_to`
  # relationships: those attributes are synthesized by a DSL transformer
  # (`Ash.Resource.Transformers.BelongsToAttribute`) that runs *after* the
  # `before_compile` hook generating these specs, so an accepted FK such as
  # `requested_role_id` is not (yet) a resource attribute at generation time.
  # Reading the relationship's own definition keeps the generated input map
  # closed over the full accepted surface (FK inputs included) without
  # waiting for transformers.
  defp accepted_attribute(resource, name) do
    case Ash.Resource.Info.attribute(resource, name) do
      nil -> belongs_to_fk_attribute(resource, name)
      attribute -> attribute
    end
  end

  # Mirrors the attribute `BelongsToAttribute` would create:
  #
  #   * name: the relationship's `source_attribute` (defaults to `<name>_id`)
  #   * type: `attribute_type` override, else `:uuid`
  #   * allow_nil?: false for primary-key FKs, else the relationship's
  #     `allow_nil?`; FK attributes carry no default
  #
  # Only relationships that define their attribute participate (`define_attribute?
  # false` means the FK does not exist unless declared explicitly, in which case
  # the plain attribute lookup already resolved it).
  defp belongs_to_fk_attribute(resource, name) do
    resource
    |> Ash.Resource.Info.relationships()
    |> Enum.find(&belongs_to_fk?(&1, name))
    |> case do
      nil ->
        nil

      relationship ->
        %{
          name: relationship.source_attribute,
          type: relationship.attribute_type || :uuid,
          constraints: [],
          allow_nil?: if(relationship.primary_key?, do: false, else: relationship.allow_nil?),
          default: nil
        }
    end
  end

  defp belongs_to_fk?(relationship, name) do
    relationship.type == :belongs_to and
      Map.get(relationship, :define_attribute?, true) and
      (relationship.source_attribute == name or relationship.name == name)
  end

  # Resolve the action's accepted attributes without waiting for DSL
  # transformers (specs are generated in `before_compile`, before
  # `Ash.Resource.Transformers.DefaultAccept` runs), mirroring that
  # transformer's logic:
  #
  #   * `:read` and generic actions take no accepted attributes
  #   * hard `:destroy` actions accept nothing
  #   * otherwise: the action's explicit `accept`, falling back to the
  #     resource's `default_accept` (or `:*` for embedded resources), with
  #     `:*` expanding to public writable attributes
  defp action_accept(resource, action) do
    case action.type do
      type when type in [:read, :action] ->
        []

      :destroy ->
        if Map.get(action, :soft?, false) do
          resolve_accept(resource, action)
        else
          []
        end

      _ ->
        resolve_accept(resource, action)
    end
  end

  defp resolve_accept(resource, action) do
    default_accept =
      case default_accept_option(resource) do
        nil -> if Ash.Resource.Info.embedded?(resource), do: :*, else: []
        value -> value
      end

    # An unspecified `accept` shows up as `nil`/`[]`, so an empty accept falls
    # back to `default_accept`. Falling back is the sound direction (the
    # accepted contract must not be narrower than the runtime).
    accept = Map.get(action, :accept) || []

    accept =
      if accept == [] do
        default_accept
      else
        accept
      end

    accept
    |> List.wrap()
    |> Enum.flat_map(fn
      :* -> public_writable_attributes(resource)
      name -> [name]
    end)
    |> case do
      [] ->
        # The DSL config may not be readable yet while the resource itself
        # is still compiling; widening to all public writable attributes keeps
        # the accepted contract sound (never narrower than the runtime).
        if action.type in [:create, :update] do
          public_writable_attributes(resource)
        else
          []
        end

      attrs ->
        attrs
    end
  end

  # Reads the resource's `default_accept` while the resource is still being
  # compiled (specs are generated in the `before_compile` hook, *before* the
  # `Ash.Resource.Transformers.DefaultAccept` transformer runs). In that phase
  # the section options are neither persisted as functions nor as a module
  # attribute yet — they only live in the compiler process dictionary under
  # `{resource, :spark, path}` (see `Spark.Dsl.Extension`). For
  # already-compiled hosts (domain/namespace generation) the process entry is
  # gone and `Spark.Dsl.Extension.get_opt/3` resolves it instead.
  defp default_accept_option(resource) do
    case Process.get({resource, :spark, [:actions]}) do
      %{opts: opts} when is_list(opts) ->
        Keyword.get(opts, :default_accept)

      _ ->
        Spark.Dsl.Extension.get_opt(resource, [:actions], :default_accept)
    end
  end

  defp public_writable_attributes(resource) do
    resource
    |> Ash.Resource.Info.attributes()
    |> Enum.filter(&(&1.public? and Map.get(&1, :writable?, true)))
    |> Enum.map(& &1.name)
  end

  defp attribute_required?(action, attribute) do
    allow_nil_input = action |> Map.get(:allow_nil_input, []) |> List.wrap()
    require_attributes = action |> Map.get(:require_attributes, []) |> List.wrap()

    cond do
      attribute.name in allow_nil_input -> false
      attribute.name in require_attributes -> true
      action.type == :create -> not attribute.allow_nil? and is_nil(attribute.default)
      true -> false
    end
  end

  # ─── positional argument types ─────────────────────────────────────────────

  defp positional_type(resource, action, interface, {:optional, key}) do
    positional_type(resource, action, interface, key)
  end

  defp positional_type(resource, action, interface, key) do
    cond do
      argument = Enum.find(action.arguments, &(&1.name == key)) ->
        to_spec_type(argument.type, argument.constraints || [])

      attribute = accepted_attribute(resource, key) ->
        to_spec_type(attribute.type, attribute.constraints || [])

      custom_input = Enum.find(interface.custom_inputs || [], &(&1.name == key)) ->
        to_spec_type(custom_input.type, custom_input.constraints || [])

      calculation = Enum.find(Ash.Resource.Info.calculations(resource), &(&1.name == key)) ->
        to_spec_type(calculation.type, calculation.constraints || [])

      true ->
        quote(do: term())
    end
  end

  defp calc_arg_type(resource, calculation, interface, {:optional, binding}),
    do: calc_arg_type(resource, calculation, interface, binding)

  defp calc_arg_type(resource, calculation, interface, {:optional, binding, _default}),
    do: calc_arg_type(resource, calculation, interface, binding)

  defp calc_arg_type(resource, calculation, interface, {:arg, name}),
    do: calc_arg_type(resource, calculation, interface, name)

  defp calc_arg_type(resource, _calculation, _interface, {:ref, name}) do
    case Ash.Resource.Info.attribute(resource, name) do
      nil -> quote(do: term())
      attribute -> to_spec_type(attribute.type, attribute.constraints || [])
    end
  end

  defp calc_arg_type(resource, calculation, interface, name) do
    cond do
      argument = Enum.find(calculation.arguments || [], &(&1.name == name)) ->
        to_spec_type(argument.type, argument.constraints || [])

      attribute = Ash.Resource.Info.attribute(resource, name) ->
        to_spec_type(attribute.type, attribute.constraints || [])

      custom_input = Enum.find(interface.custom_inputs || [], &(&1.name == name)) ->
        to_spec_type(custom_input.type, custom_input.constraints || [])

      true ->
        quote(do: term())
    end
  end

  # The subject position of update/destroy interfaces genuinely accepts records,
  # changesets, queries and identifiers (see `resolve_update_subject_with_record/8`),
  # so it stays dynamic per the soundness rule.
  defp record_arg_type, do: quote(do: term())

  # ─── params & return types ─────────────────────────────────────────────────

  defp params_type(:create, input_ref) do
    quote do
      unquote(input_ref) | [unquote(input_ref)] | keyword() | nil
    end
  end

  defp params_type(_type, input_ref) do
    quote do
      unquote(input_ref) | keyword() | nil
    end
  end

  defp subject_return_type(:read), do: quote(do: Ash.Query.t())
  defp subject_return_type(:action), do: quote(do: Ash.ActionInput.t())
  defp subject_return_type(_), do: quote(do: Ash.Changeset.t())

  defp return_type(action, interface, bang?) do
    error = quote(do: Ash.Error.t())
    record = quote(do: Ash.Resource.Record.t())
    bulk = quote(do: Ash.BulkResult.t())
    notifications = quote(do: [Ash.Notifier.Notification.t()])

    # bulk update/destroy only happen when the subject is resolved without a record
    bulk? = action.type in [:update, :destroy] and not interface.require_reference?

    case action.type do
      :create ->
        if bang? do
          union([record, bulk])
        else
          union([
            tuple([:ok, record]),
            tuple([:ok, record, notifications]),
            tuple([:error, error]),
            bulk
          ])
        end

      :update ->
        cond do
          bang? and bulk? ->
            union([record, tuple([record, notifications]), bulk])

          bang? ->
            union([record, tuple([record, notifications])])

          bulk? ->
            union([
              tuple([:ok, record]),
              tuple([:ok, record, notifications]),
              tuple([:error, error]),
              bulk
            ])

          true ->
            union([
              tuple([:ok, record]),
              tuple([:ok, record, notifications]),
              tuple([:error, error])
            ])
        end

      :destroy ->
        cond do
          bang? and bulk? ->
            union([:ok, record, notifications, bulk])

          bang? ->
            union([:ok, record, notifications])

          bulk? ->
            union([
              :ok,
              tuple([:ok, record]),
              tuple([:ok, notifications]),
              tuple([:ok, record, notifications]),
              tuple([:error, error]),
              bulk
            ])

          true ->
            union([
              :ok,
              tuple([:ok, record]),
              tuple([:ok, notifications]),
              tuple([:ok, record, notifications]),
              tuple([:error, error])
            ])
        end

      :read ->
        if interface.get? do
          # `not_found_error?` can be overridden per-call via opts, so nil is always possible
          if bang? do
            union([record, nil])
          else
            union([tuple([:ok, union([record, nil])]), tuple([:error, error])])
          end
        else
          if bang? do
            union([[record], quote(do: Ash.Page.page()), quote(do: Enumerable.t())])
          else
            union([
              tuple([:ok, union([[record], quote(do: Ash.Page.page())])]),
              tuple([:error, error])
            ])
          end
        end

      :action ->
        value =
          case Map.get(action, :returns) do
            nil -> quote(do: term())
            returns -> to_spec_type(returns, Map.get(action, :constraints) || [])
          end

        if bang? do
          value
        else
          union([tuple([:ok, value]), tuple([:error, error])])
        end
    end
  end

  # ─── AST helpers ───────────────────────────────────────────────────────────

  defp maybe_spec(interface, function_key, name, args, return_fun) do
    if function_key in interface.functions do
      [spec_ast(name, args, return_fun)]
    else
      []
    end
  end

  defp spec_ast(name, args, return_fun) do
    signature = {name, [], args}

    quote do
      @spec unquote(signature) :: unquote(return_fun.())
    end
  end

  defp tuple([a, b]), do: {a, b}
  defp tuple(elements), do: {:{}, [], elements}

  defp union([one]), do: one

  defp union(list) do
    list
    |> Enum.reverse()
    |> Enum.reduce(fn item, acc -> {:|, [], [item, acc]} end)
  end

  # ─── Ash type → Elixir typespec mapping ────────────────────────────────────

  defp to_spec_type(nil, _constraints), do: quote(do: term())

  defp to_spec_type({:array, inner}, constraints) do
    quote do
      [unquote(to_spec_type(inner, Keyword.get(constraints, :items, [])))]
    end
  end

  defp to_spec_type(type, constraints) when is_atom(type) do
    type =
      case safe_get_type(type) do
        {:ok, resolved} -> resolved
        :error -> type
      end

    case type do
      Ash.Type.String -> quote(do: String.t())
      Ash.Type.CiString -> quote(do: String.t())
      Ash.Type.Integer -> quote(do: integer())
      Ash.Type.Float -> quote(do: float())
      Ash.Type.Decimal -> quote(do: Decimal.t())
      Ash.Type.Boolean -> quote(do: boolean())
      Ash.Type.UUID -> quote(do: String.t())
      Ash.Type.UUIDv7 -> quote(do: String.t())
      Ash.Type.Date -> quote(do: Date.t())
      Ash.Type.Time -> quote(do: Time.t())
      Ash.Type.TimeUsec -> quote(do: Time.t())
      Ash.Type.DateTime -> quote(do: NaiveDateTime.t())
      Ash.Type.NaiveDatetime -> quote(do: NaiveDateTime.t())
      Ash.Type.UtcDatetime -> quote(do: DateTime.t())
      Ash.Type.UtcDatetimeUsec -> quote(do: DateTime.t())
      Ash.Type.Binary -> quote(do: binary())
      Ash.Type.Term -> quote(do: term())
      Ash.Type.Atom -> atom_spec_type(constraints)
      Ash.Type.Module -> quote(do: module())
      Ash.Type.Map -> map_spec_type(constraints)
      Ash.Type.Keyword -> map_spec_type(constraints)
      Ash.Type.Struct -> quote(do: map())
      Ash.Type.Union -> quote(do: term())
      other -> non_primitive_spec_type(other, constraints)
    end
  end

  defp to_spec_type(_type, _constraints), do: quote(do: term())

  defp safe_get_type(type) do
    {:ok, Ash.Type.get_type(type)}
  rescue
    _ -> :error
  end

  defp atom_spec_type(constraints) do
    case Keyword.get(constraints, :one_of) do
      values when is_list(values) and values != [] ->
        values |> Enum.map(&literal_atom/1) |> union()

      _ ->
        quote(do: atom())
    end
  end

  defp map_spec_type(constraints) do
    case Keyword.get(constraints, :fields) do
      fields when is_list(fields) and fields != [] ->
        entries =
          Enum.map(fields, fn {name, config} ->
            required? = not Keyword.get(config, :allow_nil?, true)
            marker = if required?, do: :required, else: :optional
            type = to_spec_type(Keyword.get(config, :type), Keyword.get(config, :constraints, []))

            {{marker, [], [name]}, type}
          end)

        {:%{}, [], entries}

      _ ->
        quote(do: map())
    end
  end

  defp non_primitive_spec_type(type, constraints) do
    cond do
      Code.ensure_loaded?(type) == true and Ash.Type.NewType.new_type?(type) ->
        {subtype, merged} = TypeResolver.unwrap_new_type(type, constraints)
        to_spec_type(subtype, merged)

      Code.ensure_loaded?(type) == true and Spark.implements_behaviour?(type, Ash.Type.Enum) ->
        enum_spec_type(type)

      true ->
        # embedded resources and other custom types accept broad maps/values at
        # the accepted boundary, so they stay dynamic rather than narrowed
        quote(do: term())
    end
  rescue
    _ -> quote(do: term())
  end

  defp enum_spec_type(type) do
    values =
      if function_exported?(type, :values, 0) do
        type.values()
      else
        []
      end

    case values do
      [] -> quote(do: atom())
      values -> values |> Enum.map(&literal_atom/1) |> union()
    end
  end

  defp literal_atom(value) when is_atom(value), do: value
  defp literal_atom(value), do: Macro.escape(value)

  # ─── plumbing ──────────────────────────────────────────────────────────────

  defp eval!(ast, env) do
    {value, _} = Code.eval_quoted(ast, [], env)
    value
  end

  defp eval_optional(nil, _env), do: nil
  defp eval_optional(ast, env), do: eval!(ast, env)

  defp short_name(resource) do
    resource |> Module.split() |> List.last() |> Macro.underscore() |> String.to_atom()
  rescue
    _ -> :resource
  end

  defp warn(module, message) do
    IO.warn("#{inspect(module)}: #{message}")
  end
end
