# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

# Dialyzer conformance run for generated code interface specs.
#
# Usage:  MIX_ENV=test mix run scripts/dialyzer_interface_specs.exs
#
# Compiles the fixtures in test/fixtures/interface_spec_dialyzer with
# `config :ash, :generate_interface_specs, true`, builds (and caches) a PLT
# containing ash + its dependencies, then runs success-typing analysis over
# three call-site modules:
#
#   * CallsClean       — expected: no warnings
#   * CallsWrongArity  — expected: warnings (calls to non-existent arities)
#   * CallsWrongKeys   — warnings documented honestly (see the module's docs)
#
# Exits non-zero if the expectations fail.

Application.put_env(:ash, :generate_interface_specs, true)

fixture_dir = Path.absname("test/fixtures/interface_spec_dialyzer")
beam_dir = Path.join(System.tmp_dir!(), "interface_spec_dialyzer_beams")
File.rm_rf!(beam_dir)
File.mkdir_p!(beam_dir)

fixture_sources = [
  Path.join(fixture_dir, "dialyzer_fixtures.ex"),
  Path.join(fixture_dir, "calls_clean.ex"),
  Path.join(fixture_dir, "calls_missing_required_key.ex"),
  Path.join(fixture_dir, "calls_extra_key.ex")
]

{_, 0} = System.cmd("mix", ["compile"], env: [{"MIX_ENV", "test"}])

{:ok, _modules, %{compile_warnings: compile_warnings}} =
  Kernel.ParallelCompiler.compile_to_path(fixture_sources, beam_dir, return_diagnostics: true)

Enum.each(compile_warnings, fn {_file, msgs} ->
  Enum.each(List.wrap(msgs), fn msg -> IO.puts(IO.iodata_to_binary(msg)) end)
end)

Code.prepend_path(beam_dir)

plt_path = Path.absname("_build/test/dialyzer_interface_specs.plt")

# every loadable beam of every OTP/Elixir app and mix dependency
deps_ebins =
  :code.all_available()
  |> Enum.map(fn {_name, path, _loaded} -> to_string(path) end)
  |> Enum.filter(
    &(String.ends_with?(&1, ".beam") and File.exists?(&1) and
        not String.contains?(&1, ".mix/archives"))
  )
  |> Enum.map(&String.to_charlist/1)

IO.puts("Building PLT with #{length(deps_ebins)} beams (cached at #{plt_path})...")

plt_run_quiet = fn opts ->
  try do
    :dialyzer.run(opts)
  catch
    :throw, {:dialyzer_error, msg} ->
      IO.puts("dialyzer warning during PLT step: " <> IO.iodata_to_binary(msg))
      :error
  end
end

_ignored =
  plt_run_quiet.(
    analysis_type: :plt_build,
    output_plt: String.to_charlist(plt_path),
    apps: [:erts, :kernel, :stdlib, :crypto]
  )

fixture_beams =
  beam_dir
  |> Path.join("*.beam")
  |> Path.wildcard()
  |> Enum.map(&String.to_charlist/1)

plt_add_result =
  plt_run_quiet.(
    analysis_type: :plt_add,
    init_plt: String.to_charlist(plt_path),
    files: deps_ebins ++ fixture_beams
  )

if !File.exists?(plt_path) do
  raise "PLT was not created at " <> plt_path
end

_ = plt_add_result

analyze = fn module, expectation ->
  beam = Path.join(beam_dir, "#{module}.beam" |> String.replace_prefix("", "Elixir."))

  beam =
    if File.exists?(beam) do
      beam
    else
      Path.join(beam_dir, "Elixir.#{module}.beam")
    end

  {warnings_kind, warnings} =
    case :dialyzer.run(
           analysis_type: :succ_typings,
           init_plt: String.to_charlist(plt_path),
           files: [String.to_charlist(beam)],
           check_plt: false
         ) do
      {:ok, warnings} -> {:ok, warnings}
      {:warnings, warnings} -> {:warnings, warnings}
      warnings when is_list(warnings) -> {:warnings, warnings}
    end

  _ = warnings_kind

  IO.puts("\n== #{inspect(module)} (expected: #{expectation}) ==")

  formatted =
    Enum.map(warnings, fn
      {tag, {file, line}, msg} when is_binary(msg) or is_list(msg) ->
        text = if is_binary(msg), do: msg, else: IO.iodata_to_binary(msg)

        IO.puts("  [#{tag}] #{Path.basename(to_string(file))}:#{line} #{text}")

        {tag, text}

      {tag, location, msg} ->
        text = inspect(msg, pretty: true, limit: 10)

        IO.puts("  [#{tag}] #{inspect(location)} #{text}")

        {tag, text}
    end)

  case expectation do
    :no_warnings ->
      if formatted == [] do
        IO.puts("  PASS: no warnings")
        :ok
      else
        IO.puts("  FAIL: expected no warnings, got #{length(formatted)}")
        :error
      end

    :warnings ->
      if formatted != [] do
        IO.puts("  PASS: #{length(formatted)} warning(s) reported")
        :ok
      else
        IO.puts("  FAIL: expected warnings, got none")
        :error
      end

    :any ->
      IO.puts("  INFO: #{length(formatted)} warning(s) reported (documented limitation)")
      :ok
  end
end

results = [
  analyze.("DialyzerFixtures.CallsClean", :no_warnings),
  analyze.("DialyzerFixtures.CallsMissingRequiredKey", :warnings),
  analyze.("DialyzerFixtures.CallsExtraKey", :warnings)
]

# Wrong ARITIES are caught by the Elixir compiler itself (the interface module
# is loaded at compile time), not by dialyzer — demonstrate that here:
arity_source = Path.join(beam_dir, "calls_wrong_arity.ex")

arity_code = ~S"""
defmodule DialyzerFixtures.CallsWrongArity do
  def run do
    # register_thing!/2 takes (input, opts) — 3 args does not exist
    _ = DialyzerFixtures.Domain.register_thing!(%{name: "a"}, [], :extra)
    :ok
  end
end
"""

File.write!(arity_source, arity_code)

arity_rejected? =
  case Kernel.ParallelCompiler.compile([arity_source]) do
    {:error, _, _} -> true
    # undefined-function diagnostics arrive as compile warnings
    {:ok, _, warnings} -> warnings != []
    _ -> false
  end

IO.puts("\nWrong-arity direct call rejected by the Elixir compiler: #{arity_rejected?}")

results = [arity_rejected? | results]

if Enum.all?(results, &(&1 == true or &1 == :ok)) do
  IO.puts("\nDIALYZER CONFORMANCE PASSED")
else
  IO.puts("\nDIALYZER CONFORMANCE FAILED")
  System.halt(1)
end
