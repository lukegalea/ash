# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Info.Manifest.Semantic do
  @moduledoc """
  Emits the v0 *semantic manifest* — the RFC `semantic-manifest-v0` layer on
  top of `Ash.Info.Manifest` (`manifest_version "0"`).

  Where `Ash.Info.Manifest` describes the runtime API surface, this module
  adds what a tool needs to point back at *source* (RFC section 0):

    * source spans projected from the annotations Spark already records;
    * stable, structural symbol ids (`ash:v0:<module>#<dsl_path>/<name>`);
    * three digests per symbol (`identity` / `shape` / `content`);
    * provenance chains where they are inferable;
    * the accepted-vs-normalized type split.

  Documents are **per-module** (RFC section 3.4) and are plain string-keyed
  maps, JSON-ready and conforming to `docs/rfc/semantic-manifest-v0.schema.json`.
  The emitter runs post-compile and never loads or executes the module.

  Emission is opt-in: `mix ash.manifest.dump --semantic`, or
  `Ash.Info.Manifest.generate(otp_app: :my_app, semantic: true)`, which also
  stows the per-module documents under `manifest.custom[:semantic]`.
  """

  alias Ash.Info.Manifest.Semantic.{
    Canonical,
    Fields,
    Spans,
    Symbols,
    TypeTerms
  }

  @manifest_version "0"

  @doc "The manifest version this emitter produces: major version only."
  def manifest_version, do: @manifest_version

  @doc """
  Generates the v0 semantic manifest document for one DSL module.

  Returns `{:ok, doc}` where `doc` is a JSON-ready string-keyed map, or
  `{:error, term}` when the module is not a Spark DSL module.
  """
  @spec generate(atom(), keyword()) :: {:ok, map()} | {:error, term()}
  def generate(module, opts \\ []) when is_atom(module) do
    module_kind = module_kind(module)

    if module_kind do
      {:ok, build_document(module, module_kind, opts)}
    else
      {:error, "#{inspect(module)} is not an Ash resource or domain"}
    end
  end

  @doc """
  Generates per-module documents for every domain and resource of an OTP app.

  ## Options

    * `:modules` — restrict to these modules;
    * `:include_private_*?` — the same visibility options
      `Ash.Info.Manifest.Generator` takes, with the same defaults.

  Returns `{:ok, %{module_string => doc}}`.
  """
  @spec generate_for_app(atom(), keyword()) :: {:ok, %{String.t() => map()}}
  def generate_for_app(otp_app, opts \\ []) do
    only = Keyword.get(opts, :modules)

    modules =
      otp_app
      |> Ash.Info.domains_and_resources()
      |> Enum.flat_map(fn {domain, resources} -> [domain | resources] end)
      |> Enum.uniq()
      |> then(fn mods ->
        if only, do: Enum.filter(mods, &(&1 in only)), else: mods
      end)

    docs =
      Map.new(modules, fn module ->
        case generate(module, opts) do
          {:ok, doc} -> {inspect(module), doc}
          {:error, _} -> {inspect(module), nil}
        end
      end)

    {:ok, Map.reject(docs, fn {_k, v} -> is_nil(v) end)}
  end

  # --- document assembly ------------------------------------------------------

  defp build_document(module, module_kind, opts) do
    module_string = inspect(module)
    module_file = declaration_file(module)

    ctx = %{
      module: module,
      module_string: module_string,
      module_file: module_file,
      capabilities: capabilities(module),
      data_layer: Ash.DataLayer.data_layer(module),
      opts: opts
    }

    {symbols, relations, types} = symbols_and_relations(module_kind, ctx)

    {symbols, relations, types} =
      if spans_absent?(symbols) and not debug_info?() do
        # No annotation anywhere and the running compiler confirms
        # debug_info is off: the span-less-ness is an artifact of
        # compilation, not a property of the declarations. Rebuild with
        # `spans_available?: false` so provenance reports "declaration site
        # not recorded" instead of asserting the transformer heuristic for
        # every hand-written symbol (RFC section 4.5: a span-less document
        # is legal; section 2.3: annotations exist only under debug_info).
        ctx = %{ctx | opts: Keyword.put(ctx.opts, :spans_available?, false)}
        symbols_and_relations(module_kind, ctx)
      else
        {symbols, relations, types}
      end

    files = files(module, symbols)
    extensions = extension_modules(module)

    doc = %{
      "manifest_version" => @manifest_version,
      "ash_schema_version" => Ash.Info.Manifest.schema_version(),
      "emitter" => %{"name" => "ash.manifest.dump --semantic", "version" => ash_version()},
      "toolchain" => toolchain(),
      "module" => module_string,
      "module_kind" => module_kind,
      "extensions" => Enum.map(extensions, &inspect/1),
      "types" => types,
      "files" => files,
      "symbols" => symbols,
      "relations" => Enum.sort_by(relations, &{&1["from"], &1["to"], &1["kind"]}),
      "hashes" => nil
    }

    doc = maybe_diagnose_spans(doc, symbols)
    inputs = inputs_digest(doc, files, extensions)

    doc
    |> Map.put("hashes", %{
      "inputs" => inputs,
      "manifest" => Canonical.digest(Map.delete(doc, "hashes"))
    })
  end

  defp spans_absent?(symbols) do
    not Enum.any?(symbols, &match?(%{"file" => _}, &1["span"]))
  end

  defp symbols_and_relations("resource", ctx) do
    include = fn flag, entity ->
      Keyword.get(ctx.opts, flag, false) || Map.get(entity, :public?, true)
    end

    {resource_symbol, relations} = Symbols.resource_symbol(ctx.module, ctx)

    attribute_symbols =
      attributes(ctx.module, ctx.opts)
      |> Enum.map(&Fields.attribute_symbol(&1, ctx))

    calculation_symbols =
      calculations(ctx.module, ctx.opts)
      |> Enum.map(&Fields.calculation_symbol(&1, ctx))

    aggregate_symbols =
      aggregates(ctx.module, ctx.opts)
      |> Enum.map(&Fields.aggregate_symbol(&1, ctx))

    relationship_symbols =
      relationships(ctx.module, ctx.opts)
      |> Enum.flat_map(fn rel ->
        {symbol, []} = Fields.relationship_symbol(rel, ctx)
        [{symbol, destination_relation(resource_symbol["id"], rel)}]
      end)

    action_argument_symbols =
      ctx.module
      |> Spark.Dsl.Extension.get_entities([:actions])
      |> Enum.filter(&include.(:include_private_actions?, &1))
      |> Enum.flat_map(&Fields.action_symbols(&1, ctx))

    {code_interface_symbols, code_interface_relations} = Symbols.code_interface_symbols(ctx)

    policy_symbols = Symbols.policy_symbols(ctx)
    section_symbols = Symbols.section_symbols(ctx)

    contains =
      Enum.map(
        section_symbols ++
          attribute_symbols ++
          calculation_symbols ++
          aggregate_symbols ++
          relationship_symbols_plus(relationship_symbols) ++
          action_argument_symbols ++
          code_interface_symbols ++
          policy_symbols,
        fn symbol ->
          %{"from" => resource_symbol["id"], "to" => symbol["id"], "kind" => "contains"}
        end
      )

    symbols =
      [resource_symbol] ++
        section_symbols ++
        attribute_symbols ++
        calculation_symbols ++
        aggregate_symbols ++
        Enum.map(relationship_symbols, &elem(&1, 0)) ++
        action_argument_symbols ++
        policy_symbols ++
        code_interface_symbols

    # Every type_ref with a module anywhere in the document — typed slots,
    # accepted/normalized inputs, returns, metadata, defaults, code-interface
    # params/success/error — must have a types-table entry and a
    # references_named_type relation (RFC section 4.1, review finding S12).
    {named_type_relations, named_modules} =
      Enum.map_reduce(symbols, MapSet.new(), fn symbol, acc ->
        modules = TypeTerms.collect_named_types(symbol, MapSet.new())

        relations =
          Enum.map(modules, fn type_module ->
            %{"from" => symbol["id"], "to" => type_module, "kind" => "references_named_type"}
          end)

        {relations, MapSet.union(acc, modules)}
      end)

    relations =
      relations ++
        contains ++
        List.flatten(named_type_relations) ++
        code_interface_relations ++
        Enum.map(relationship_symbols, &elem(&1, 1))

    types =
      named_modules
      |> Enum.map(&TypeTerms.named_type_entry/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(& &1["module"])

    {symbols, relations, types}
  end

  defp symbols_and_relations("domain", ctx) do
    # v0 prototype: domains get a shell document. Resource-level code
    # interfaces are rooted at the resource (RFC 4.3 keeps domain-owned ids
    # for domain-level defines, which the prototype does not yet enumerate).
    symbol =
      %{
        "id" => Symbols.symbol_id(ctx.module_string, [], "domain"),
        "kind" => "domain",
        "name" => short_name(ctx.module),
        "dsl_path" => [],
        "span" => nil,
        "property_spans" => %{},
        "id_stability" => "named",
        "provenance" => [%{"stage" => "declared", "by" => nil, "note" => "domain module"}]
      }
      |> Symbols.remap_hashes()

    {[symbol], [], []}
  end

  defp symbols_and_relations(_other, _ctx), do: {[], [], []}

  defp relationship_symbols_plus(relationship_symbols),
    do: Enum.map(relationship_symbols, &elem(&1, 0))

  defp destination_relation(resource_id, rel) do
    %{
      "from" => resource_id,
      "to" => inspect(rel.destination),
      "kind" => "references_resource",
      "note" => "relationship #{Atom.to_string(rel.name)}"
    }
  end

  defp attributes(module, opts) do
    if Keyword.get(opts, :include_private_attributes?, false) do
      Ash.Resource.Info.attributes(module)
    else
      Ash.Resource.Info.public_attributes(module)
    end
  end

  defp calculations(module, opts) do
    if Keyword.get(opts, :include_private_calculations?, false) do
      Ash.Resource.Info.calculations(module)
    else
      Ash.Resource.Info.public_calculations(module)
    end
  end

  defp aggregates(module, opts) do
    if Keyword.get(opts, :include_private_aggregates?, false) do
      Ash.Resource.Info.aggregates(module)
    else
      Ash.Resource.Info.public_aggregates(module)
    end
  end

  defp relationships(module, opts) do
    if Keyword.get(opts, :include_private_relationships?, false) do
      Ash.Resource.Info.relationships(module)
    else
      Ash.Resource.Info.public_relationships(module)
    end
  end

  # --- files, toolchain, hashes -------------------------------------------------

  # `files[]` includes injector files (RFC section 7.3): editing any file that
  # contributed DSL must invalidate the manifest. v0 cannot distinguish a
  # `__using__` injector from a fragment without the proposed attribution
  # hook, so any span file other than the module's own declaration is listed
  # with the open-ended "injector" role.
  defp files(module, symbols) do
    declaration = declaration_file(module)

    declaration_entry =
      if declaration do
        [%{"path" => declaration, "digest" => file_digest(declaration), "role" => "declaration"}]
      else
        [%{"path" => "unknown", "digest" => Canonical.digest("unknown"), "role" => "declaration"}]
      end

    injector_files =
      symbols
      |> Enum.flat_map(fn symbol ->
        Enum.concat([
          span_files(symbol["span"]),
          span_files(symbol["provenance"]),
          span_files(symbol["property_spans"])
        ])
      end)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == declaration))
      |> Enum.sort()
      |> Enum.map(fn path ->
        %{"path" => path, "digest" => file_digest(path), "role" => "injector"}
      end)

    declaration_entry ++ injector_files
  end

  defp span_files(%{"file" => file}) when is_binary(file), do: [file]

  defp span_files(span) when is_map(span),
    do: Enum.flat_map(span, fn {_key, value} -> span_files(value) end)

  defp span_files(_), do: []

  defp file_digest(path) do
    case File.read(path) do
      {:ok, bytes} -> Canonical.digest_bytes(bytes)
      _ -> Canonical.digest("missing:" <> path)
    end
  end

  defp declaration_file(module) do
    case Code.ensure_loaded?(module) && module.module_info(:compile)[:source] do
      nil -> nil
      charlist -> Spans.normalize_file(charlist)
    end
  end

  defp extension_modules(module) do
    case Code.ensure_loaded?(module) && module.module_info(:attributes)[:extensions] do
      extensions when is_list(extensions) -> extensions
      _ -> []
    end
  end

  # RFC section 7.3: the invalidation key is files + extensions digest +
  # toolchain digest. Extension digests use BEAM module checksums, not
  # versions, because a locally modified extension changes behaviour without
  # changing a version string. We run post-compile, so the checksums are
  # already in memory.
  defp inputs_digest(_doc, files, extensions) do
    extensions_digest =
      Canonical.digest(
        Enum.map(Enum.sort(extensions, &(inspect(&1) <= inspect(&2))), fn ext ->
          %{"module" => inspect(ext), "beam_digest" => beam_digest(ext)}
        end)
      )

    toolchain_digest =
      Canonical.digest(%{
        "elixir" => System.version(),
        "otp" => to_string(:erlang.system_info(:otp_release)),
        "spark" => app_version(:spark),
        "ash" => ash_version(),
        "emitter" => "ash.manifest.dump --semantic"
      })

    Canonical.digest(%{
      "files" => Enum.map(files, & &1["digest"]),
      "extensions" => extensions_digest,
      "toolchain" => toolchain_digest
    })
  end

  defp beam_digest(module) do
    case Code.ensure_loaded?(module) && module.module_info(:md5) do
      md5 when is_binary(md5) -> Base.encode16(md5, case: :lower)
      _ -> "unavailable"
    end
  end

  defp toolchain do
    %{
      "elixir" => System.version(),
      "otp" => to_string(:erlang.system_info(:otp_release)),
      "spark" => app_version(:spark),
      "ash" => ash_version(),
      "debug_info" => debug_info?()
    }
  end

  defp debug_info? do
    Code.get_compiler_option(:debug_info)
  rescue
    _ -> false
  end

  defp app_version(app) do
    case Application.spec(app, :vsn) do
      nil -> nil
      vsn -> to_string(vsn)
    end
  end

  defp ash_version, do: app_version(:ash)

  # RFC section 9.7 asks whether --semantic should warn when the app was
  # compiled without debug_info. Rather than warn, a conforming emitter can
  # carry the fact in `diagnostics[]`: every span is null, which is legal.
  #
  # `Code.get_compiler_option(:debug_info)` reflects the *running* VM's
  # compiler setting, not how the app was compiled, so it is ORed with the
  # empirical signal: did any symbol actually carry a span?
  defp maybe_diagnose_spans(doc, symbols) do
    spans_found? = Enum.any?(symbols, &match?(%{"file" => _}, &1["span"]))
    debug_info = debug_info?() or spans_found?

    doc =
      Map.update!(doc, "toolchain", fn toolchain ->
        Map.put(toolchain, "debug_info", debug_info)
      end)

    if debug_info do
      doc
    else
      Map.put(doc, "diagnostics", [
        %{
          "severity" => "warning",
          "message" =>
            "The app appears to have been compiled without debug_info; every span is null. " <>
              "Recompile with debug_info to emit source spans.",
          "span" => nil,
          "symbol" => nil,
          "source" => "ash.manifest.dump --semantic"
        }
      ])
    end
  end

  # --- misc -----------------------------------------------------------------

  defp module_kind(module) do
    cond do
      Code.ensure_loaded?(module) == false -> nil
      Ash.Resource.Info.resource?(module) -> "resource"
      Spark.Dsl.is?(module, Ash.Domain) -> "domain"
      Spark.Dsl.is?(module, Spark.Dsl) -> "dsl_module"
      true -> nil
    end
  end

  defp capabilities(module) do
    case Ash.DataLayer.data_layer(module) do
      nil ->
        nil

      data_layer ->
        {filter_caps, _sort_caps} =
          Ash.Info.Manifest.Generator.CapabilitiesBuilder.build(
            resources_by_data_layer: %{data_layer => [module]}
          )

        filter_caps
    end
  end

  defp short_name(module) when is_atom(module), do: module |> Module.split() |> List.last()
end
