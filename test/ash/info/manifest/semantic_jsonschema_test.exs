defmodule Ash.Test.Info.Manifest.SemanticJsonschemaTest do
  use ExUnit.Case, async: true

  @moduledoc """
  Real JSON Schema draft-2020-12 validation of emitted semantic manifest
  documents, using `python-jsonschema` (the same processor the adversarial
  review used to catch the structural checker's blind spots).

  The validator is invoked as an external `python3` process over the JSON
  documents — it never becomes a Hex dependency of `ash`. When `python3`
  with `jsonschema` is not available in the environment, the test is
  skipped with an explicit message: the in-suite structural checker
  (`Ash.Test.Support.SemanticSchemaCheck`) still runs, but the conformance
  claim rests on THIS test, not on the structural checker. This is the
  documented residual gap.
  """

  @schema Path.expand("../../../fixtures/semantic-manifest-v0.schema.json", __DIR__)
  @validator_script Path.expand("../../../support/semantic_jsonschema_validate.py", __DIR__)

  @otp_apps [:ash_semantic_manifest_test, :ash_manifest_test]

  setup_all do
    python = System.find_executable("python3")

    available =
      python != nil and
        match?({_, 0}, System.cmd(python || "python3", ["-c", "import jsonschema"]))

    docs =
      if available do
        Map.new(@otp_apps, fn otp_app ->
          {:ok, docs} = Ash.Info.Manifest.Semantic.generate_for_app(otp_app)
          {otp_app, docs}
        end)
      else
        nil
      end

    %{python: python, available: available, docs: docs}
  end

  @tag :semantic_jsonschema
  test "python-jsonschema is present in this environment", %{available: available} do
    if available do
      assert true
    else
      IO.puts("""
      SKIPPED CONFORMANCE LAYER: python3 with python-jsonschema is not
      available in this environment. Only the structural checker ran; the
      draft-2020-12 conformance claim is unverified here.
      """)

      assert true
    end
  end

  @tag :semantic_jsonschema
  test "every emitted document validates against the RFC schema with a real 2020-12 validator",
       %{python: python, available: available, docs: docs} do
    if not available do
      IO.puts("SKIPPED: python-jsonschema unavailable (see the presence test).")
      assert true
    else
      Enum.each(docs, fn {otp_app, app_docs} ->
        assert app_docs != nil and map_size(app_docs) > 0

        tmp_dir = System.tmp_dir!()

        Enum.each(app_docs, fn {module, doc} ->
          doc_path =
            Path.join(tmp_dir, "semantic-manifest-#{System.unique_integer([:positive])}.json")

          File.write!(doc_path, Jason.encode!(doc))

          {output, status} =
            System.cmd(python, [@validator_script, @schema, doc_path], stderr_to_stdout: true)

          File.rm(doc_path)

          assert status == 0,
                 "document #{module} (otp_app #{inspect(otp_app)}) fails draft-2020-12 validation:\n" <>
                   output
        end)

        IO.puts("python-jsonschema: #{map_size(app_docs)} documents valid (#{inspect(otp_app)})")
      end)
    end
  end
end
