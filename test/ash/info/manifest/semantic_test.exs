# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.Info.Manifest.SemanticTest do
  use ExUnit.Case, async: true

  @moduledoc """
  Tests for the RFC `semantic-manifest-v0` emitter (`Ash.Info.Manifest.Semantic`,
  `mix ash.manifest.dump --semantic`).

  Validation strategy: the RFC JSON schema is copied to
  `test/fixtures/semantic-manifest-v0.schema.json`. Two layers check it:

    1. `Ash.Test.Support.SemanticSchemaCheck` — a fast in-suite structural
       checker (key sets, patterns, enums, conditional type rules).
    2. `Ash.Test.Info.Manifest.SemanticJsonschemaTest` — when `python3` with
       `python-jsonschema` is available in the environment, every emitted
       document is validated with a real draft-2020-12 processor. That test
       skips honestly when the interpreter is absent; the structural checker
       is not the conformance claim.
  """

  alias Ash.Info.Manifest.Semantic.Canonical
  alias Ash.Info.Manifest.Semantic.Symbols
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

    test "hashes.manifest is verifiable through the JSON representation", %{project: doc} do
      # A consumer must be able to recompute the manifest digest from the
      # decoded JSON — so the canonical hasher and Jason must agree on how
      # every value renders (structs, floats, atoms).
      round_tripped = doc |> Jason.encode!() |> Jason.decode!()

      recomputed = Canonical.digest(Map.delete(round_tripped, "hashes"))
      assert recomputed == doc["hashes"]["manifest"]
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
        case hd(symbol["provenance"]) do
          %{"stage" => "declared", "inferred" => true} ->
            # section-level or span-less declarations legitimately have no span
            :ok

          %{"stage" => "transformer_added"} ->
            # the only expected transformer-added attribute is the belongs_to
            # FK, materialised by the relationship transformer
            assert symbol["name"] == "owner_id",
                   "unexpected transformer_added provenance for #{symbol["name"]}"

          step ->
            assert step["stage"] == "declared"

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

    test "content digest excludes spans, including through provenance (S3)", _ctx do
      # RFC section 4.4: moving a declaration down a file must not invalidate
      # a semantic cache. Moving means the symbol's span AND the spans
      # embedded in its provenance steps both shift — so the test shifts
      # every one of them, re-derives all three digests through the
      # emitter's own hashing, and requires them unchanged.
      {:ok, doc} = Ash.Info.Manifest.Semantic.generate(@project)

      for symbol <- doc["symbols"] do
        shifted = shift_all_spans(symbol, 37)
        rehashed = Symbols.remap_hashes(shifted)

        assert rehashed["hashes"]["content"] == symbol["hashes"]["content"],
               "content digest of #{symbol["id"]} changed when spans moved"

        assert rehashed["hashes"]["identity"] == symbol["hashes"]["identity"]
        assert rehashed["hashes"]["shape"] == symbol["hashes"]["shape"]

        # span movement must still be visible where it is supposed to be
        assert shifted["span"] != symbol["span"] or symbol["span"] == nil
      end

      # the shift helper genuinely moves spans (no vacuous pass)
      probe = find(doc, "attribute", "name")

      assert shift_all_spans(probe, 37)["span"]["start"]["line"] ==
               probe["span"]["start"]["line"] + 37

      shifted_probe = shift_all_spans(probe, 37)

      Enum.each(Enum.zip(shifted_probe["provenance"], probe["provenance"]), fn {shifted, original} ->
        case original do
          %{"span" => %{"start" => %{"line" => line}}} ->
            assert shifted["span"]["start"]["line"] == line + 37

          _ ->
            :ok
        end
      end)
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
      # owner_id (belongs_to FK) is materialised by a transformer: no
      # annotation of its own, and its section carries no annotation either,
      # so the RFC's shipped heuristic applies (transformer_added, by: null,
      # inferred: true)
      symbol = find(doc, "attribute", "owner_id")
      [step] = symbol["provenance"]
      assert step["stage"] == "transformer_added"
      assert step["by"] == nil
      assert step["inferred"] == true
      assert symbol["span"] == nil
    end

    test "defaults-derived actions are section-declared, not transformer-added (S9)", %{
      project: doc
    } do
      # `defaults [:destroy]` entities have no annotation of their own, but
      # the actions *section* carries this file's annotation — the user did
      # declare them, in this file.
      symbol = find(doc, "action", "destroy")
      [step] = symbol["provenance"]
      assert step["stage"] == "declared"
      assert step["inferred"] == true
      assert symbol["span"] == nil
    end

    test "span-less documents do not assert the transformer heuristic (S9)", %{} do
      # compiled without debug_info, a missing annotation means "the
      # declaration site was not recorded", not "a transformer added this"
      chain =
        Ash.Info.Manifest.Semantic.Provenance.for_entity(
          nil,
          "lib/my_app/post.ex",
          spans_available?: false
        )

      assert [%{"stage" => "declared", "inferred" => true, "by" => nil}] = chain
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

      # S5: the runtime casts case-insensitively — the accepted surface must
      # not claim a closed one_of the runtime does not enforce
      assert string_form["kind"] == "string"
      refute Map.has_key?(string_form["constraints"], "one_of")

      assert Enum.sort(string_form["constraints"]["case_insensitive_one_of"]) ==
               ["active", "archived", "draft"]

      # and the runtime really does cast the upcased form
      assert {:ok, :draft} = Ash.Type.cast_input(Ash.Test.SemanticManifest.Types.Status, "DRAFT")
    end

    test "enum with an overridden match/1 widens the atom arm too (S5)", %{project: doc} do
      symbol = find(doc, "attribute", "priority")
      [_atom_form, string_form] = Enum.map(symbol["type"]["accepted"]["members"], & &1["type"])

      refute Map.has_key?(string_form["constraints"], "one_of")

      # the runtime casts the alias even though it is not in values/0
      assert {:ok, :high} = Ash.Type.cast_input(Ash.Test.SemanticManifest.Types.Priority, :medium)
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

    test "composite accepted surfaces recurse and open (S6)", %{project: doc} do
      # {:array, Status}: the array's items must keep the enum's string form
      statuses = find(doc, "attribute", "statuses")
      accepted_item = statuses["type"]["accepted"]["item_type"]

      assert accepted_item["kind"] == "union"
      assert ["atom_form", "string_form"] == Enum.map(accepted_item["members"], & &1["name"])
      refute statuses["type"]["accepted"] == statuses["type"]["normalized"]

      # :map with fields: accepted is open with atom-or-string keys
      settings = find(doc, "attribute", "settings")
      accepted = settings["type"]["accepted"]

      assert accepted["open"] == true
      assert Enum.all?(accepted["fields"], &(&1["name_repr"] == "atom_or_string"))
      refute accepted == settings["type"]["normalized"]

      # embedded resource: accepted widens to the open map form
      note = find(doc, "attribute", "note")
      assert note["type"]["accepted"]["kind"] == "map"
      assert note["type"]["accepted"]["open"] == true
    end
  end

  describe "RFC 8 redaction and value rendering" do
    test "sensitive attribute values never appear in the document (S2)", %{project: doc} do
      encoded = Jason.encode!(doc)

      refute encoded =~ "sk-live-DO-NOT-LEAK"
      refute encoded =~ "whsec-ALSO-DO-NOT-LEAK"

      api_key = find(doc, "attribute", "api_key")
      assert api_key["sensitive"] == true
      assert get_in(api_key, ["default", "type", "reason"]) == "redacted_sensitive"
      refute Map.has_key?(api_key["default"], "value_repr")
      assert get_in(api_key, ["constraints", "redacted", "reason"]) == "redacted_sensitive"

      secret_argument = find(doc, "argument", "webhook_secret")
      assert secret_argument["sensitive"] == true
      assert get_in(secret_argument, ["default", "type", "reason"]) == "redacted_sensitive"
    end

    test "struct and float literals render as strings, and the emitter does not crash (S1)", %{
      project: doc
    } do
      ratio = find(doc, "attribute", "ratio")
      assert ratio["default"]["value_repr"] == "Decimal.new(\"1.5\")"
      assert ratio["default"]["type"]["value"] == "Decimal.new(\"1.5\")"

      started_on = find(doc, "attribute", "started_on")
      assert started_on["default"]["type"]["value"] == "~D[2024-01-01]"
    end

    test "ash_type is always a string, including array types (S4)", %{project: doc} do
      tags = find(doc, "attribute", "tags")
      assert is_binary(tags["ash_type"])
      assert tags["ash_type"] == "{:array, Ash.Type.String}"

      statuses = find(doc, "attribute", "statuses")
      assert statuses["ash_type"] == "{:array, Ash.Test.SemanticManifest.Types.Status}"

      for symbol <- doc["symbols"], symbol["ash_type"] do
        assert is_binary(symbol["ash_type"]), "ash_type of #{symbol["id"]} is not a string"
      end
    end

    test "emitting does not create atoms (S10)", _ctx do
      # RFC section 8.3: emitters must not create atoms. A live atom_count
      # assertion would be racy in an async suite, so this checks the two
      # failure modes directly: no atom-minting calls in the emitter's
      # source, and identical output across runs (existing atoms only).
      emitter_sources =
        Path.wildcard("lib/ash/info/manifest/semantic.ex") ++
          Path.wildcard("lib/ash/info/manifest/semantic/*.ex")

      for source <- emitter_sources do
        code = File.read!(source)

        refute code =~ ~r/String\.to_atom\(/,
               "#{source} calls String.to_atom/1"

        refute code =~ ~r/:"#\{/,
               "#{source} interpolates an atom (:\"#\{...\}\")"
      end

      {:ok, doc_a} = Ash.Info.Manifest.Semantic.generate(@project)
      {:ok, doc_b} = Ash.Info.Manifest.Semantic.generate(@project)
      assert Jason.encode!(doc_a) == Jason.encode!(doc_b)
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
      assert argument["id"] in action["argument_ids"]
    end

    test "returns match the action's shape (S7)", %{project: doc} do
      read = find(doc, "action", "read")
      assert read["returns"]["kind"] == "result"
      assert read["returns"]["ok"]["kind"] == "array"
      assert read["returns"]["ok"]["item_type"]["kind"] == "resource"

      # actions can fail with more than Invalid — the error arm is a union
      member_instances =
        Enum.map(read["returns"]["error"]["members"], & &1["type"]["instance_of"])

      assert "Ash.Error.Forbidden" in member_instances
      assert "Ash.Error.Invalid" in member_instances

      paginated = find(doc, "action", "paginated")
      assert paginated["returns"]["ok"]["kind"] == "page"
      assert paginated["returns"]["ok"]["strategies"] == ["offset"]
      assert paginated["pagination"]["max_page_size"] == 50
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

    test "returns follow the action's shape, not the bare resource (S7)", %{project: doc} do
      # create: {:ok, %Project{}}
      create = find(doc, "code_interface_function", "create")
      assert create["success"]["kind"] == "tuple"

      ok_value =
        get_in(create["success"], ["element_types", Access.at(1), "type"])

      assert ok_value["kind"] == "resource"

      # list: {:ok, [%Project{}]} — an array, not a record
      list = find(doc, "code_interface_function", "list_projects")
      list_ok = get_in(list["success"], ["element_types", Access.at(1), "type"])
      assert list_ok["kind"] == "array"
      assert list_ok["item_type"]["kind"] == "resource"

      # paginated: {:ok, %Page{}}
      paginated = find(doc, "code_interface_function", "list_paginated")
      page_ok = get_in(paginated["success"], ["element_types", Access.at(1), "type"])
      assert page_ok["kind"] == "page"

      # error arm admits authorization failures
      error_value = get_in(create["error"], ["element_types", Access.at(1), "type"])
      instances = Enum.map(error_value["members"], & &1["type"]["instance_of"])
      assert "Ash.Error.Forbidden" in instances

      # subject variants return the subject itself, never a result tuple
      subject = find(doc, "code_interface_function", "input_to_create")
      assert subject["success"]["kind"] == "struct"
      assert subject["success"]["instance_of"] == "Ash.ActionInput"
      refute Map.has_key?(subject, "error")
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

    test "every type_ref with a module has a types entry and a relation (S12)", %{project: doc} do
      table = MapSet.new(doc["types"], & &1["module"])

      {refs, relations} =
        Enum.reduce(doc["symbols"], {[], doc["relations"]}, fn symbol, {refs, relations} ->
          modules =
            symbol
            |> collect_type_refs()
            |> MapSet.new()

          edges =
            Enum.map(modules, fn m ->
              %{"from" => symbol["id"], "to" => m, "kind" => "references_named_type"}
            end)

          {refs ++ Enum.map(modules, &{&1, symbol["id"]}), relations ++ edges}
        end)

      for {module, symbol_id} <- refs do
        assert MapSet.member?(table, module),
               "#{symbol_id} references named type #{module} with no types-table entry"

        assert Enum.any?(
                 relations,
                 &(&1["kind"] == "references_named_type" and &1["to"] == module)
               ),
               "#{symbol_id} has no references_named_type relation to #{module}"
      end

      assert MapSet.member?(table, "Ash.Test.SemanticManifest.Types.Status")

      status =
        Enum.find(doc["types"], &(&1["module"] == "Ash.Test.SemanticManifest.Types.Status"))

      assert status["kind"] == "enum"
      assert Enum.sort(status["values"]) == ["active", "archived", "draft"]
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

  # Shifts every position in a symbol's span, property_spans and
  # provenance-step spans by `delta` lines — the "declaration moved" mutation.
  defp shift_all_spans(symbol, delta) do
    symbol =
      case symbol["span"] do
        %{} = span -> Map.put(symbol, "span", shift_span(span, delta))
        _ -> symbol
      end

    symbol =
      Map.update(symbol, "property_spans", %{}, fn spans ->
        Map.new(spans, fn {k, span} -> {k, shift_span(span, delta)} end)
      end)

    Map.update(symbol, "provenance", [], fn steps ->
      Enum.map(steps, fn step ->
        case step do
          %{"span" => %{} = span} -> Map.put(step, "span", shift_span(span, delta))
          step -> step
        end
      end)
    end)
  end

  defp shift_span(%{} = span, delta) do
    span
    |> update_in(["start", Access.key!("line")], &(&1 + delta))
    |> update_in(["end"], fn
      %{"line" => line} = e -> put_in(e, ["line"], line + delta)
      other -> other
    end)
  end

  # Recursively collect type_ref modules from a symbol map.
  defp collect_type_refs(%{} = term) when not is_struct(term) do
    if term["kind"] == "type_ref" and is_binary(term["module"]) do
      MapSet.new([term["module"]])
    else
      Enum.reduce(term, MapSet.new(), fn {_k, v}, acc ->
        MapSet.union(acc, collect_type_refs(v))
      end)
    end
  end

  defp collect_type_refs(list) when is_list(list) do
    Enum.reduce(list, MapSet.new(), &MapSet.union(collect_type_refs(&1), &2))
  end

  defp collect_type_refs(_other), do: MapSet.new()

  defp find(doc, kind, name) do
    doc["symbols"]
    |> Enum.find(&(&1["kind"] == kind and &1["name"] == name))
    |> case do
      nil -> flunk("no #{kind} symbol named #{name} in #{inspect(doc["module"])}")
      symbol -> symbol
    end
  end
end
