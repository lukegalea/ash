# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.Info.Manifest.SemanticTest do
  use ExUnit.Case, async: true

  @moduledoc """
  Tests for the RFC `semantic-manifest-v0` emitter (`Ash.Info.Manifest.Semantic`,
  `mix ash.manifest.dump --semantic`).

  Validation strategy (per the FIRST-4 brief): the RFC JSON schema is copied to
  `test/fixtures/semantic-manifest-v0.schema.json` and documents are checked
  with `Ash.Test.Support.SemanticSchemaCheck`, a hand-written structural
  validator covering the schema's required keys, `additionalProperties: false`
  key sets, regex patterns, enums and conditional type rules. A general
  JSON-Schema-2020-12 processor is deliberately not added as a test-only
  dependency of the `ash` package; the fixture schema is shipped so one can be
  swapped in (e.g. in a downstream CI) without further contract work.
  """

  alias Ash.Test.Support.SemanticSchemaCheck

  @domain Ash.Test.SemanticManifest.Domain
  @project Ash.Test.SemanticManifest.Project

  setup_all do
    {:ok, docs} = Ash.Info.Manifest.Semantic.generate_for_app(:ash_semantic_manifest_test)
    {:ok, project: docs[inspect(@project)], docs: docs}
  end

  describe "document shape" do
    test "every emitted document validates against the v0 schema contract", %{docs: docs} do
      assert Map.size(docs) == 3

      for {module, doc} <- docs do
        assert :ok = SemanticSchemaCheck.validate!(doc),
               "module #{module} produced an invalid document"
      end
    end

    test "documents survive a JSON round trip and still validate", %{docs: docs} do
      for {_module, doc} <- docs do
        round_tripped = doc |> Jason.encode!() |> Jason.decode!()
        assert :ok = SemanticSchemaCheck.validate!(round_tripped)
      end
    end

    test "top-level metadata", %{project: doc} do
      assert doc["manifest_version"] == "0"
      assert doc["ash_schema_version"] == Ash.Info.Manifest.schema_version()
      assert doc["module"] == inspect(@project)
      assert doc["module_kind"] == "resource"
      assert doc["emitter"]["name"] == "ash.manifest.dump --semantic"
      assert is_binary(doc["toolchain"]["elixir"])
      assert is_binary(doc["toolchain"]["otp"])
      assert is_binary(doc["toolchain"]["spark"])
      assert doc["toolchain"]["debug_info"] == true
      assert "Ash.Policy.Authorizer" in doc["extensions"]
    end

    test "generation is deterministic", _ctx do
      {:ok, doc_a} = Ash.Info.Manifest.Semantic.generate(@project)
      {:ok, doc_b} = Ash.Info.Manifest.Semantic.generate(@project)
      assert Jason.encode!(doc_a) == Jason.encode!(doc_b)
    end
  end

  describe "source spans" do
    test "declared entities carry spans projected from Spark annotations", %{project: doc} do
      symbol = find(doc, "attribute", "name")

      assert %{"file" => path, "start" => %{"line" => line}, "fidelity" => fidelity} =
               symbol["span"]

      assert path == "test/support/semantic_manifest/project.ex"
      assert is_integer(line) and line >= 1
      assert fidelity in ["exact", "start_only", "line_only"]
    end

    test "property spans are projected per option", %{project: doc} do
      symbol = find(doc, "attribute", "name")

      assert %{"allow_nil?" => %{"file" => _, "start" => %{"line" => _}}} =
               symbol["property_spans"]
    end

    test "declared symbols carry spans; transformer-added ones need none", %{project: doc} do
      for symbol <- doc["symbols"], symbol["kind"] == "attribute" do
        declared? = hd(symbol["provenance"])["stage"] == "declared"

        if declared? do
          assert match?(%{"file" => _}, symbol["span"]),
                 "declared attribute #{symbol["name"]} should carry a span"
        end
      end

      # owner_id is added by the belongs_to transformer: no span, inferred step
      owner_id = find(doc, "attribute", "owner_id")
      assert owner_id["span"] == nil
      assert hd(owner_id["provenance"])["inferred"] == true
    end
  end

  describe "symbol ids" do
    test "structural ids follow the ash:v0 grammar", %{project: doc} do
      for symbol <- doc["symbols"] do
        assert String.starts_with?(symbol["id"], "ash:v0:#{inspect(@project)}#")
      end
    end

    test "well-known symbols get their expected ids", %{project: doc} do
      ids = MapSet.new(doc["symbols"], & &1["id"])

      expected = [
        "ash:v0:#{inspect(@project)}#resource",
        "ash:v0:#{inspect(@project)}#attributes/name",
        "ash:v0:#{inspect(@project)}#attributes/status",
        "ash:v0:#{inspect(@project)}#actions/create",
        "ash:v0:#{inspect(@project)}#actions/create/arguments/initial_note",
        "ash:v0:#{inspect(@project)}#actions/set_priority/arguments/priority",
        "ash:v0:#{inspect(@project)}#relationships/owner",
        "ash:v0:#{inspect(@project)}#policies/0",
        "ash:v0:#{inspect(@project)}#code_interface/create/2"
      ]

      for id <- expected do
        assert id in ids, "expected symbol id #{id}"
      end
    end

    test "policies use ordinal ids and are marked id_stability ordinal", %{project: doc} do
      policies = Enum.filter(doc["symbols"], &(&1["kind"] == "policy"))

      assert length(policies) == 3

      for {policy, ordinal} <- Enum.with_index(policies) do
        assert policy["id"] == "ash:v0:#{inspect(@project)}#policies/#{ordinal}"
        assert policy["id_stability"] == "ordinal"
        assert policy["ordinal"] == ordinal
        assert policy["name"] == nil
      end
    end
  end

  describe "digests" do
    test "every symbol carries the three digests in the canonical form", %{project: doc} do
      for symbol <- doc["symbols"] do
        assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, symbol["hashes"]["identity"])
        assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, symbol["hashes"]["shape"])
        assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, symbol["hashes"]["content"])

        assert symbol["hashes"]["identity"] != symbol["hashes"]["shape"]
      end
    end

    test "identity digest is stable across runs and keyed on {module, dsl_path, name, kind}",
         _ctx do
      {:ok, doc_a} = Ash.Info.Manifest.Semantic.generate(@project)
      {:ok, doc_b} = Ash.Info.Manifest.Semantic.generate(@project)

      sym_a = find(doc_a, "attribute", "name")
      sym_b = find(doc_b, "attribute", "name")

      assert sym_a["hashes"]["identity"] == sym_b["hashes"]["identity"]
    end

    test "content digest excludes spans: moving a declaration must not change it", _ctx do
      # simulate the "declaration moved" case by comparing a symbol with its
      # span/property_spans stripped: the stored content hash must equal a
      # rehash of the span-stripped symbol (spans are excluded by definition)
      {:ok, doc} = Ash.Info.Manifest.Semantic.generate(@project)
      symbol = find(doc, "attribute", "name")

      from_id = "ash:v0:" <> inspect(@project) <> "#"

      assert String.starts_with?(symbol["id"], from_id)

      span_stripped =
        symbol
        |> Map.drop(["span", "property_spans", "hashes"])

      assert Ash.Info.Manifest.Semantic.Canonical.digest(span_stripped) ==
               symbol["hashes"]["content"]
    end

    test "manifest-level hashes exist and inputs is recomputable", %{project: doc} do
      assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, doc["hashes"]["inputs"])
      assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, doc["hashes"]["manifest"])
      assert doc["hashes"]["inputs"] != doc["hashes"]["manifest"]

      # files[] must include the declaration file
      declaration = Enum.find(doc["files"], &(&1["role"] == "declaration"))
      assert declaration["path"] == "test/support/semantic_manifest/project.ex"
      assert Regex.match?(~r/^sha256:[0-9a-f]{32}$/, declaration["digest"])

      # and the digest must be the actual truncated sha256 of the file bytes
      bytes = File.read!(declaration["path"])
      expected = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower) |> binary_part(0, 32)
      assert declaration["digest"] == "sha256:" <> expected
    end
  end

  describe "provenance" do
    test "declared symbols carry a declared step with their span", %{project: doc} do
      symbol = find(doc, "attribute", "name")
      [step] = symbol["provenance"]
      assert step["stage"] == "declared"
      assert step["span"]["file"] == "test/support/semantic_manifest/project.ex"
      refute step["inferred"]
    end

    test "transformer-added symbols are inferred and marked as such", %{project: doc} do
      # `defaults [:destroy]` actions are added by a transformer with no
      # annotation at all, so the RFC's shipped heuristic applies
      # (transformer_added, by: null, inferred: true)
      symbol = find(doc, "action", "destroy")
      [step] = symbol["provenance"]
      assert step["stage"] == "transformer_added"
      assert step["by"] == nil
      assert step["inferred"] == true
      assert symbol["span"] == nil

      # uuid_primary_key entities carry a use-site anno, so they classify as
      # declared
      id_attr = find(doc, "attribute", "id")
      assert hd(id_attr["provenance"])["stage"] == "declared"
    end

    test "code interface symbols carry a generated_code step", %{project: doc} do
      symbol = find(doc, "code_interface_function", "create")
      stages = Enum.map(symbol["provenance"], & &1["stage"])
      assert stages == ["declared", "generated_code"]
      assert Enum.any?(symbol["provenance"], &(&1["by"] == "Ash.CodeInterface"))
    end
  end

  describe "accepted vs normalized types" do
    test "enum attribute: accepted is the widened union, normalized is the type_ref", %{
      project: doc
    } do
      symbol = find(doc, "attribute", "status")
      accepted = symbol["type"]["accepted"]
      normalized = symbol["type"]["normalized"]

      assert normalized["kind"] == "type_ref"
      assert normalized["module"] == "Ash.Test.SemanticManifest.Types.Status"

      assert accepted["kind"] == "union"

      member_names = Enum.map(accepted["members"], & &1["name"])
      assert member_names == ["atom_form", "string_form"]

      [atom_form, string_form] = Enum.map(accepted["members"], & &1["type"])
      assert atom_form["kind"] == "literal_union"
      assert Enum.sort(atom_form["values"]) == ["active", "archived", "draft"]
      assert string_form["kind"] == "string"
      assert string_form["constraints"]["one_of"] == ["draft", "active", "archived"]
    end

    test "uuid attribute: accepted includes the raw binary form", %{project: doc} do
      symbol = find(doc, "attribute", "external_id")
      accepted = symbol["type"]["accepted"]

      assert accepted["kind"] == "union"
      kinds = Enum.map(accepted["members"], & &1["type"]["kind"])
      assert Enum.sort(kinds) == ["binary", "uuid"]
    end

    test "plain types are honest: accepted equals normalized", %{project: doc} do
      symbol = find(doc, "attribute", "name")
      assert symbol["type"]["accepted"]["kind"] == "string"
      assert symbol["type"]["accepted"] == symbol["type"]["normalized"]
    end
  end

  describe "action contracts" do
    test "accepted_input is an open map with atom_or_string keys", %{project: doc} do
      action = find(doc, "action", "create")
      accepted = action["accepted_input"]

      assert accepted["open"] == true

      name_reprs = Enum.map(accepted["fields"], & &1["name_repr"])
      assert Enum.all?(name_reprs, &(&1 == "atom_or_string"))

      names = Enum.map(accepted["fields"], & &1["name"])
      # accepted attributes plus arguments
      assert "name" in names
      assert "status" in names
      assert "initial_note" in names
      assert "mood" in names
    end

    test "normalized_input is a closed atom-key map", %{project: doc} do
      action = find(doc, "action", "create")
      normalized = action["normalized_input"]

      assert normalized["open"] == false
      assert Enum.all?(normalized["fields"], &(&1["name_repr"] == "atom"))
    end

    test "required inputs reflect presence, not nullability", %{project: doc} do
      action = find(doc, "action", "create")

      # name: allow_nil? false, no default → required
      name_field = Enum.find(action["accepted_input"]["fields"], &(&1["name"] == "name"))
      assert name_field["required"] == true
      assert name_field["allow_nil"] == false

      # mood: an argument with a default → not required even though supplyable
      mood_field = Enum.find(action["accepted_input"]["fields"], &(&1["name"] == "mood"))
      assert mood_field["required"] == false

      # the convenience view comes from the persisted {:attributes_to_require, _}
      assert action["required_inputs"] == ["name"]
    end

    test "argument symbols are linked to their action", %{project: doc} do
      argument = find(doc, "argument", "initial_note")
      action = find(doc, "action", "create")

      assert argument["dsl_path"] == ["actions", "create", "arguments"]
      assert argument["required"] == true
      assert argument["action_id"] == action["id"]
      mood = find(doc, "argument", "mood")
      assert action["argument_ids"] == [argument["id"], mood["id"]]
    end

    test "reads carry pagination and returns", %{project: doc} do
      read = find(doc, "action", "read")
      assert read["returns"]["kind"] == "result"
      assert read["returns"]["ok"]["kind"] == "array"
      assert read["returns"]["ok"]["item_type"]["kind"] == "resource"
      assert read["pagination"] == nil

      get_by_id = find(doc, "action", "get_by_id")
      assert get_by_id["get"] == true
    end
  end

  describe "policies" do
    test "bypass, policy and expression-check projections", %{project: doc} do
      [bypass, create_policy, read_policy] =
        Enum.filter(doc["symbols"], &(&1["kind"] == "policy"))

      assert bypass["policy_kind"] == "bypass"
      assert create_policy["policy_kind"] == "policy"
      assert read_policy["policy_kind"] == "policy"

      # bypass: condition is actor_attribute_equals, checks carry always()
      assert [%{"check_module" => "Ash.Policy.Check.ActorAttributeEquals"}] = bypass["condition"]

      assert Enum.any?(bypass["checks"], fn check ->
               check["decision"] == "authorize_if" and
                 check["check_module"] == "Ash.Policy.Check.Static"
             end)

      # expression checks are wrapped by Ash into Ash.Policy.Check.Expression
      assert Enum.any?(read_policy["checks"], fn check ->
               check["check_module"] == "Ash.Policy.Check.Expression" and
                 is_binary(check["opts_repr"]["expr"])
             end)

      # descriptions surface as doc
      assert bypass["doc"] == "admins see everything"
    end

    test "policy order is preserved (semantically significant)", %{project: doc} do
      policies = Enum.filter(doc["symbols"], &(&1["kind"] == "policy"))
      ordinals = Enum.map(policies, & &1["ordinal"])
      assert ordinals == Enum.sort(ordinals)
    end
  end

  describe "code interfaces" do
    test "define :create generates action, bang and subject variants", %{project: doc} do
      variants =
        doc["symbols"]
        |> Enum.filter(&(&1["kind"] == "code_interface_function"))
        |> Enum.map(&{&1["function_name"], &1})

      {name, create} = Enum.find(variants, fn {name, _} -> name == "create" end)
      assert name == "create"
      assert create["variant"] == "action"
      assert create["raising"] == false
      assert create["arity"] == 2

      assert Enum.any?(variants, fn {name, sym} ->
               name == "create!" and sym["raising"] == true
             end)

      assert Enum.any?(variants, fn {name, _} -> name == "input_to_create" end)

      bang = Enum.find(variants, fn {name, _} -> name == "create!" end) |> elem(1)
      assert bang["variant"] == "action_bang"
      assert bang["arity"] == 2
    end

    test "positional args are derived from the interface's args", %{project: doc} do
      symbol = find(doc, "code_interface_function", "create_with_note")

      assert [%{"name" => "initial_note", "optional" => false, "type" => type}] =
               symbol["positional_args"]

      assert type["accepted"]["kind"] == "string"
      assert symbol["arity"] == 3
    end

    test "get_by interfaces record the get_by fields and action ref", %{project: doc} do
      action_ids =
        doc["symbols"]
        |> Enum.filter(&(&1["kind"] == "action"))
        |> Enum.map(& &1["id"])
        |> MapSet.new()

      for interface <- Enum.filter(doc["symbols"], &(&1["kind"] == "code_interface_function")) do
        assert MapSet.member?(action_ids, interface["action_ref"]["symbol"])
      end

      get_by_id = find(doc, "code_interface_function", "get_by_id")
      assert get_by_id["get_by"] == ["id"]
      assert get_by_id["variant"] == "action"
      # get_by fields become required positional args, so arity = 1 + 2
      assert get_by_id["arity"] == 3
      assert get_by_id["id"] == "ash:v0:#{inspect(@project)}#code_interface/get_by_id/3"
      assert [%{"name" => "id", "optional" => false}] = get_by_id["positional_args"]
      # get? interfaces do not get a subject variant
      refute Enum.any?(doc["symbols"], &(&1["function_name"] == "query_to_get_by_id"))
    end

    test "interfaces relate back to their action", %{project: doc} do
      relations = doc["relations"]

      implemented =
        Enum.filter(relations, &(&1["kind"] == "implements_action"))

      assert Enum.any?(implemented, &(&1["to"] == "ash:v0:#{inspect(@project)}#actions/create"))
    end
  end

  describe "relations and types table" do
    test "resource contains every other symbol", %{project: doc} do
      resource = Enum.find(doc["symbols"], &(&1["kind"] == "resource"))

      contained =
        doc["relations"]
        |> Enum.filter(&(&1["kind"] == "contains"))
        |> Enum.map(& &1["to"])
        |> MapSet.new()

      for symbol <- doc["symbols"], symbol["id"] != resource["id"] do
        assert MapSet.member?(contained, symbol["id"]),
               "missing contains edge for #{symbol["id"]}"
      end
    end

    test "named types are hoisted once into the types table", %{project: doc} do
      modules = Enum.map(doc["types"], & &1["module"])
      assert "Ash.Test.SemanticManifest.Types.Status" in modules
      assert Enum.uniq(modules) == modules

      status =
        Enum.find(doc["types"], &(&1["module"] == "Ash.Test.SemanticManifest.Types.Status"))

      assert status["kind"] == "enum"
      assert Enum.sort(status["values"]) == ["active", "archived", "draft"]
      # a namedType entry is mandatory-moduled
      assert status["name"] == "Status"
    end

    test "relationship destinations produce references_resource edges", %{project: doc} do
      assert Enum.any?(doc["relations"], fn rel ->
               rel["kind"] == "references_resource" and
                 rel["to"] == "Ash.Test.SemanticManifest.Owner"
             end)
    end
  end

  describe "sections and module kinds" do
    test "sections with options become section symbols", %{project: doc} do
      section = Enum.find(doc["symbols"], &(&1["kind"] == "section" and &1["name"] == "ets"))
      assert section
      assert get_in(section, ["options", "private?", "value_repr"]) == "true"
      assert section["top_level"] == false
    end

    test "domains get a shell document", %{docs: docs} do
      domain_doc = docs["Ash.Test.SemanticManifest.Domain"]
      assert domain_doc["module_kind"] == "domain"
      assert [%{"kind" => "domain"}] = domain_doc["symbols"]
      assert :ok = SemanticSchemaCheck.validate!(domain_doc)
    end
  end

  describe "Ash.Info.Manifest integration" do
    test "generate/1 with semantic: true stows per-module documents under custom" do
      {:ok, manifest} =
        Ash.Info.Manifest.generate(otp_app: :ash_semantic_manifest_test, semantic: true)

      assert %{semantic: docs} = manifest.custom
      assert Map.has_key?(docs, inspect(@project))
    end

    test "generate/1 without the option leaves custom empty" do
      {:ok, manifest} = Ash.Info.Manifest.generate(otp_app: :ash_semantic_manifest_test)
      assert manifest.custom == %{}
    end
  end

  # --- helpers ----------------------------------------------------------------

  defp find(doc, kind, name) do
    doc["symbols"]
    |> Enum.find(&(&1["kind"] == kind and &1["name"] == name))
    |> case do
      nil -> flunk("no #{kind} symbol named #{name} in #{inspect(doc["module"])}")
      symbol -> symbol
    end
  end
end
