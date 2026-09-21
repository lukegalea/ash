# SPDX-FileCopyrightText: 2025 ash contributors <https://github.com/ash-project/ash/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Ash.Test.CodeInterfaceSpecGeneratorTest do
  @moduledoc """
  Conformance tests for `Ash.CodeInterface.SpecGenerator`.

  The fixture resources in `test/support/interface_spec` are compiled with
  `config :ash, :generate_interface_specs, true` (set in `config/config.exs`
  for the test env), so their beams carry the generated `@type`/`@spec`
  declarations. These tests assert the specs exist, are syntactically
  loadable (via `:beam_lib` chunks and `Code.Typespec`), have arities matching
  the generated functions, and carry the documented input/return shapes.
  """
  use ExUnit.Case, async: true

  @domain Ash.Test.InterfaceSpec.Domain
  @post Ash.Test.InterfaceSpec.Post
  @comment Ash.Test.InterfaceSpec.Comment
  @posts_namespace Ash.Test.InterfaceSpec.Post.Posts

  describe "specs exist and are loadable" do
    test "beams carry the abstract_code chunk and specs parse via Code.Typespec" do
      for module <- [@post, @domain, @comment, @posts_namespace] do
        beam_path = :code.which(module)
        assert is_list(beam_path) and beam_path != ~c""

        assert {:ok, {_module, [abstract_code: {:raw_abstract_v1, _}]}} =
                 :beam_lib.chunks(beam_path, [:abstract_code])

        assert {:ok, specs} = Code.Typespec.fetch_specs(module)
        assert specs != []
      end
    end

    test "every generated interface function has a spec with matching arity" do
      expected = [
        {:create, 3},
        {:create!, 3},
        {:changeset_to_create, 3},
        {:can_create, 4},
        {:can_create?, 4},
        {:by_title, 2},
        {:by_title!, 2},
        {:can_by_title, 3},
        {:can_by_title?, 3},
        {:publish, 3},
        {:publish!, 3},
        {:changeset_to_publish, 3},
        {:rename, 3},
        {:rename!, 3},
        {:purge, 4},
        {:purge!, 4},
        {:shout, 3},
        {:shout!, 3},
        {:title_with_status, 2},
        {:title_with_status!, 2}
      ]

      specs = fetch_specs(@post)

      for {name, arity} <- expected do
        assert function_exported?(@post, name, arity),
               "expected #{@post}.#{name}/#{arity} to exist"

        assert Map.has_key?(specs, {name, arity}), "expected a spec for #{name}/#{arity}"
      end
    end
  end

  describe "named input types (accepted contract)" do
    test "create_input documents required and optional keys" do
      type = fetch_type(@post, :create_input)

      # required(:title) => String.t()
      assert {:required, :title, {:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}} =
               map_entry(type, :title, :required)

      # positional interface args (:bonus) are excluded from the map
      refute Enum.any?(map_entries(type), fn
               {:type, _, _kind, [{:atom, _, :bonus}, _]} -> true
               _ -> false
             end)

      # optional(:status) => :draft | :published | :archived
      assert {:optional, :status,
              {:type, _, :union,
               [
                 {:atom, _, :draft},
                 {:atom, _, :published},
                 {:atom, _, :archived}
               ]}} = map_entry(type, :status, :optional)

      # optional(:tags) => [String.t()]
      assert {:optional, :tags,
              {:type, _, :list, [{:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}]}} =
               map_entry(type, :tags, :optional)
    end

    test "get? read input type contains only the argument key" do
      type = fetch_type(@post, :by_title_input)

      assert {:required, :title, {:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}} =
               map_entry(type, :title, :required)
    end

    test "specs reference the named input type" do
      spec = fetch_spec(@post, {:create, 3})
      assert contains_user_type?(spec, :create_input)
    end

    test "domain host emits specs for domain-level defines" do
      specs = fetch_specs(@domain)

      # Comment's `define :comment` on the domain (params + opts)
      assert Map.has_key?(specs, {:comment, 2})
      assert Map.has_key?(specs, {:comment!, 2})

      spec = fetch_spec(@domain, {:comment, 2})
      assert contains_user_type?(spec, :comment_input)

      assert Map.has_key?(fetch_types(@domain), :comment_input)
    end

    test "namespace interface modules receive specs" do
      specs = fetch_specs(@posts_namespace)
      assert Map.has_key?(specs, {:create_via_namespace, 3})
      assert Map.has_key?(specs, {:create_via_namespace!, 3})

      types = fetch_types(@posts_namespace)
      assert Map.has_key?(types, :create_via_namespace_input)
    end
  end

  describe "belongs_to foreign-key inputs" do
    test "accepted FK keys appear in the create input type" do
      # Comment's resource-level `define :create` generates `create_input`
      # (the domain-level `define :comment` generates `comment_input` on the
      # domain host instead)
      type = fetch_type(@comment, :create_input)

      # belongs_to :post → optional(:post_id) => String.t() (default :uuid type)
      assert {:optional, :post_id, {:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}} =
               map_entry(type, :post_id, :optional)

      # belongs_to :author (attribute_type :integer, allow_nil? false)
      # → required(:author_id) => integer()
      assert {:required, :author_id, {:type, _, :integer, []}} =
               map_entry(type, :author_id, :required)
    end

    test "accepted FK keys appear in the update input type" do
      type = fetch_type(@comment, :retarget_input)

      assert {:optional, :post_id, {:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}} =
               map_entry(type, :post_id, :optional)
    end

    test "FK inputs are members of the closed map alongside attribute inputs" do
      type = fetch_type(@comment, :create_input)

      keys =
        Enum.map(map_entries(type), fn {:type, _, kind, [{:atom, _, key}, _]} -> {kind, key} end)

      assert {:map_field_exact, :body} in keys
      assert {:map_field_exact, :author_id} in keys
      assert {:map_field_assoc, :post_id} in keys
      # closed map: nothing beyond the accepted surface
      assert length(keys) == 3
    end

    test "positional FK args are typed instead of term()" do
      spec = fetch_spec(@comment, {:repost, 4})
      assert [{:type, _, :fun, [{:type, _, :product, args}, _]}] = spec

      assert {:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]} = Enum.at(args, 1)
    end
  end

  describe "return types" do
    test "non-bang create returns ok/error/bulk union" do
      spec = fetch_spec(@post, {:create, 3})

      assert has_tuple_arm?(spec, :ok, 2)
      assert has_tuple_arm?(spec, :ok, 3)
      assert has_tuple_arm?(spec, :error, 2)
      assert contains_remote_type?(spec, Ash.BulkResult, :t)
    end

    test "bang create returns the bare record union" do
      spec = fetch_spec(@post, {:create!, 3})

      assert contains_remote_type?(spec, Ash.Resource.Record, :t)
      assert contains_remote_type?(spec, Ash.BulkResult, :t)
      refute has_tuple_arm?(spec, :error, 2)
    end

    test "update with record subject omits the bulk result arm" do
      spec = fetch_spec(@post, {:publish, 3})
      refute contains_remote_type?(spec, Ash.BulkResult, :t)
      assert has_tuple_arm?(spec, :ok, 2)
    end

    test "get? read returns {:ok, record | nil} and bang returns record | nil" do
      spec = fetch_spec(@post, {:by_title, 2})
      assert has_tuple_arm?(spec, :ok, 2)
      assert has_tuple_arm?(spec, :error, 2)

      bang_spec = fetch_spec(@post, {:by_title!, 2})
      refute has_tuple_arm?(bang_spec, :error, 2)
    end

    test "generic action returns the declared type" do
      spec = fetch_spec(@post, {:shout, 3})
      assert contains_remote_type?(spec, String, :t)
      assert has_tuple_arm?(spec, :ok, 2)

      bang_spec = fetch_spec(@post, {:shout!, 3})
      assert contains_remote_type?(bang_spec, String, :t)
      refute has_tuple_arm?(bang_spec, :error, 2)
    end

    test "calculation interfaces get safe and bang specs" do
      spec = fetch_spec(@post, {:title_with_status, 2})
      assert has_tuple_arm?(spec, :ok, 2)

      bang_spec = fetch_spec(@post, {:title_with_status!, 2})
      refute has_tuple_arm?(bang_spec, :ok, 2)
    end
  end

  describe "when disabled" do
    @describetag :tmp_dir
    test "no specs or input types are generated", %{tmp_dir: tmp_dir} do
      # compile the fixture in a subprocess (a fresh mix run) so the compiled
      # beam carries debug information that Code.Typespec can read
      fixture_source = """
      defmodule Ash.Test.InterfaceSpec.Disabled do
        use Ash.Resource,
          domain: Ash.Test.InterfaceSpec.DisabledDomain,
          data_layer: Ash.DataLayer.Ets,
          primary_read_warning?: false

        ets do
          private? true
        end

        attributes do
          uuid_primary_key :id

          attribute :name, :string do
            allow_nil? false
            public? true
          end
        end

        actions do
          default_accept [:name]
          defaults [:read]

          create :create
        end

        code_interface do
          define :create
        end
      end

      defmodule Ash.Test.InterfaceSpec.DisabledDomain do
        use Ash.Domain, validate_config_inclusion?: false

        resources do
          resource(Ash.Test.InterfaceSpec.Disabled)
        end
      end
      """

      fixture_path = Path.join(tmp_dir, "disabled_fixture.ex")
      File.write!(fixture_path, fixture_source)

      script_path = Path.join(tmp_dir, "verify_disabled.exs")

      File.write!(script_path, """
      Application.put_env(:ash, :generate_interface_specs, false)

      beam_dir = Path.join(System.tmp_dir!(), "interface_spec_disabled_beams")
      File.mkdir_p!(beam_dir)

      {:ok, modules, _} =
        Kernel.ParallelCompiler.compile_to_path([unquote(fixture_path) |> String.to_charlist()], beam_dir,
          return_diagnostics: true
        )

      Code.prepend_path(beam_dir)
      module = Ash.Test.InterfaceSpec.Disabled
      true = module in modules

      :code.purge(module)
      :code.delete(module)
      {:module, ^module} = :code.load_abs(String.to_charlist(Path.join(beam_dir, "Elixir.Ash.Test.InterfaceSpec.Disabled")))

      {:ok, specs} = Code.Typespec.fetch_specs(module)
      false = Map.has_key?(Map.new(specs), {:create, 2})
      false = Map.has_key?(Map.new(specs), {:create!, 2})

      {:ok, types} = Code.Typespec.fetch_types(module)
      false = Enum.any?(types, fn {_kind, defn} -> elem(defn, 0) == :create_input end)

      IO.puts("SPECS_OFF_OK")
      """)

      script = File.read!(script_path)

      script =
        String.replace(
          script,
          "unquote(fixture_path) |> String.to_charlist()",
          inspect(fixture_path) <> " |> String.to_charlist()"
        )

      File.write!(script_path, script)

      assert {output, 0} =
               System.cmd("mix", ["run", script_path],
                 env: [{"MIX_ENV", "test"}],
                 cd: File.cwd!(),
                 stderr_to_stdout: true
               )

      assert output =~ "SPECS_OFF_OK"
    end
  end

  describe "runtime behavior unchanged" do
    test "interfaces still function with specs attached" do
      post = @post.create!(1, %{title: "spec test"}, [])

      assert post.title == "spec test"

      assert %Ash.Test.InterfaceSpec.Post{} = @post.by_title!(%{title: "spec test"})

      assert {:ok, "FRED"} = @post.shout("fred", [])
    end
  end

  # ─── helpers ────────────────────────────────────────────────────────────────

  defp fetch_specs(module) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)
    Map.new(specs)
  end

  defp fetch_spec(module, name_arity) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)
    {_signature, spec} = List.keyfind!(specs, name_arity, 0)
    spec
  end

  defp fetch_types(module) do
    {:ok, types} = Code.Typespec.fetch_types(module)

    types
    |> Enum.filter(fn {kind, _defn} -> kind == :type end)
    |> Map.new(fn {_kind, defn} -> {elem(defn, 0), defn} end)
  end

  defp fetch_type(module, name) do
    # fetch_types entries look like {:type, {name, type_ast, []}}
    Map.fetch!(fetch_types(module), name) |> elem(1)
  end

  defp walk?(term, pred) when is_tuple(term) do
    pred.(term) or Enum.any?(Tuple.to_list(term), &walk?(&1, pred))
  end

  defp walk?(term, pred) when is_list(term), do: Enum.any?(term, &walk?(&1, pred))
  defp walk?(_term, _pred), do: false

  defp contains_user_type?(spec, name) do
    walk?(spec, &match?({:user_type, _, ^name, []}, &1))
  end

  defp contains_remote_type?(spec, module, type_name) do
    walk?(spec, &match?({:remote_type, _, [{:atom, _, ^module}, {:atom, _, ^type_name}, []]}, &1))
  end

  defp has_tuple_arm?(spec, tag, arity) do
    walk?(spec, fn
      {:type, _, :tuple, [{:atom, _, ^tag} | rest]} -> length(rest) + 1 == arity
      _ -> false
    end)
  end

  defp map_entries({:type, _, :map, fields}) when is_list(fields), do: fields
  defp map_entries(_), do: []

  # Extracts `{marker, key, value_type}` for one map field of a generated map type.
  defp map_entry(type_defn, key, marker_atom) do
    field_kind =
      if marker_atom == :required do
        :map_field_exact
      else
        :map_field_assoc
      end

    entries =
      case type_defn do
        {:type, _, :map, fields} when is_list(fields) -> fields
        _ -> []
      end

    entry = Enum.find(entries, &match?({:type, _, ^field_kind, [{:atom, _, ^key}, _]}, &1))

    case entry do
      {:type, _, ^field_kind, [{:atom, _, ^key}, value_type]} ->
        {marker_atom, key, value_type}

      nil ->
        flunk("no #{field_kind} entry for #{inspect(key)} in #{inspect(entries)}")
    end
  end
end
