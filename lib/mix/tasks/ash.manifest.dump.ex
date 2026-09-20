# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.Ash.Manifest.Dump do
  @shortdoc "Dump the Ash app manifest as JSON"
  @moduledoc """
  Generates a JSON manifest of the application's public Ash surface
  (resources, types, and action entrypoints).

      mix ash.manifest.dump [--output FILE] [--format json] [--semantic]

  ## Options

    * `--output` / `-o` - Output file path (default: stdout). With
      `--semantic`, this is treated as a directory for the per-module
      documents unless it names a single `.json` file and exactly one module
      matched.
    * `--format` - Output format, currently only "json" (default: "json")
    * `--semantic` - Emit the RFC `semantic-manifest-v0` layer instead of the
      app-scoped manifest: per-module documents with source spans, structural
      symbol ids (`ash:v0:<module>#<dsl_path>/<name>`), per-symbol identity /
      shape / content digests, provenance chains, and accepted-vs-normalized
      types. Documents are written one-per-module to
      `_build/<env>/spark_manifests/<Module>.json` by default. Spans require
      the app to have been compiled with `debug_info` (the Elixir default);
      without it the emitter still runs and every span is `null`.
    * `--per-module` - Accepted for symmetry with the RFC's examples;
      `--semantic` output is always per-module.
    * `--module` - With `--semantic`, restrict emission to one module.

  ## Examples

      mix ash.manifest.dump
      mix ash.manifest.dump --output manifest.json
      mix ash.manifest.dump -o manifest.json --format json
      mix ash.manifest.dump --semantic
      mix ash.manifest.dump --semantic --per-module -o _build/dev/spark_manifests/
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile")

    {opts, _remaining, _invalid} =
      OptionParser.parse(args,
        switches: [
          output: :string,
          format: :string,
          semantic: :boolean,
          per_module: :boolean,
          module: :string
        ],
        aliases: [o: :output]
      )

    otp_app = Mix.Project.config()[:app]
    format = Keyword.get(opts, :format, "json")
    output = Keyword.get(opts, :output)

    case format do
      "json" ->
        if Keyword.get(opts, :semantic, false) do
          generate_semantic(otp_app, output, opts)
        else
          generate_json(otp_app, output)
        end

      other ->
        Mix.raise("Unsupported format: #{other}. Currently only \"json\" is supported.")
    end
  end

  defp generate_json(otp_app, output) do
    {:ok, spec} = Ash.Info.Manifest.generate(otp_app: otp_app)

    case Ash.Info.Manifest.JsonSerializer.to_json(spec, pretty: true) do
      {:ok, json} ->
        if output do
          File.write!(output, json)
          Mix.shell().info("Manifest written to #{output}")
        else
          Mix.shell().info(json)
        end

      {:error, error} ->
        Mix.raise("Failed to serialize manifest: #{error}")
    end
  end

  defp generate_semantic(otp_app, output, opts) do
    only_module =
      case Keyword.get(opts, :module) do
        nil -> nil
        name -> String.to_existing_atom("Elixir." <> name)
      end

    case Ash.Info.Manifest.Semantic.generate_for_app(otp_app,
           modules: only_module && [only_module]
         ) do
      {:ok, docs} when map_size(docs) == 0 ->
        Mix.raise("No Ash domains or resources found for app #{inspect(otp_app)}")

      {:ok, docs} ->
        write_semantic_docs(docs, output)
    end
  end

  defp write_semantic_docs(docs, output) do
    cond do
      single_file_target?(output) and map_size(docs) == 1 ->
        [{_module, doc}] = Enum.to_list(docs)
        write_json(output, doc)
        Mix.shell().info("Semantic manifest written to #{output}")

      single_file_target?(output) ->
        Mix.raise(
          "--output with --semantic must be a directory when multiple modules are emitted " <>
            "(got #{map_size(docs)} modules), e.g. -o _build/#{Mix.env()}/spark_manifests/"
        )

      true ->
        dir = output || Path.join(["_build", to_string(Mix.env()), "spark_manifests"])
        File.mkdir_p!(dir)

        Enum.each(docs, fn {module, doc} ->
          path = Path.join(dir, "#{module}.json")
          write_json(path, doc)
        end)

        Mix.shell().info("Semantic manifests written for #{map_size(docs)} module(s) to #{dir}/")
    end
  end

  defp single_file_target?(nil), do: false

  defp single_file_target?(output) do
    String.ends_with?(output, ".json") and not File.dir?(output)
  end

  defp write_json(path, doc) do
    File.write!(path, Jason.encode!(doc, pretty: true))
  end
end
