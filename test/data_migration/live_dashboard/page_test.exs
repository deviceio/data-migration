defmodule DataMigration.LiveDashboard.PageTest do
  use DataMigration.ConnCase, async: true

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias DataMigration.LiveDashboard.Page

  @endpoint Test.Endpoint
  @pubsub_server Test.PubSub
  @topic "data-migration-logs"

  describe "init/1" do
    test "initializes with pubsub and locations", %{locations: locations} do
      assert {:ok, opts, []} = Page.init({@pubsub_server, locations})

      assert opts == %{
               topic: @topic,
               listen_to: [],
               pubsub: @pubsub_server,
               locations: locations
             }
    end

    test "initializes with custom topic", %{locations: locations} do
      custom_topic = "custom-topic"

      assert {:ok, opts, []} = Page.init({@pubsub_server, locations, topic: custom_topic})

      assert opts == %{
               topic: custom_topic,
               pubsub: @pubsub_server,
               listen_to: [],
               locations: locations
             }
    end

    test "initializes with modules to listen to", %{locations: locations} do
      assert {:ok, opts, []} =
               Page.init({@pubsub_server, locations, listen_for_logs: [FooBar.Baz]})

      assert opts == %{
               listen_to: [FooBar.Baz],
               topic: @topic,
               pubsub: @pubsub_server,
               locations: locations
             }
    end
  end

  describe "Page" do
    test "mounts successfully with default assigns", %{route: route, conn: conn} do
      assert route
      assert {:ok, _view, _html} = live(conn, route)
    end
  end

  describe "list_data_migrations/1 (regression)" do
    setup do
      :persistent_term.erase(:data_migration_list)
      :ok
    end

    test "a fresh mount reflects the true status after a migration ran, with no duplicate rows",
         %{route: route, conn: conn, repo: repo} do
      # `folder` (unlike `route`) must match what the UI sends via
      # phx-value-folder: the path relative to the app dir, not the config key.
      config_folder = Application.get_env(:data_migration, :mounted_at)

      folder =
        repo
        |> Ecto.Migrator.migrations_path(config_folder)
        |> String.split(Application.app_dir(:data_migration) <> "/", parts: 2)
        |> List.last()

      repo_param = inspect(repo)

      {:ok, view, html} = live(conn, route)
      assert html =~ "down"

      html =
        render_click(view, "navigate", %{
          "id" => "99999999999999",
          "repo" => repo_param,
          "folder" => folder
        })

      assert html =~ "down"

      render_click(view, "are-you-sure-up", %{})

      html =
        render_click(view, "migrate-up", %{
          "id" => "99999999999999",
          "repo" => repo_param,
          "folder" => folder
        })

      assert html =~ "up"

      # Simulates a reload: re-enters list_data_migrations/1, which a
      # concurrent session (e.g. the "mounts successfully" test above,
      # same async run) could otherwise have clobbered with a stale entry.
      list_html = render_click(view, "navigate", %{"action" => "list"})

      # A stale cached duplicate would show up as a second phx-value-id.
      assert list_html
             |> String.split(~s(phx-value-id="99999999999999"))
             |> length() == 2

      show_html =
        render_click(view, "navigate", %{
          "id" => "99999999999999",
          "repo" => repo_param,
          "folder" => folder
        })

      assert show_html =~ ~s(data-status="up")
      refute show_html =~ ~s(data-status="down")
    end

    test "compiles a file again only once it changes, and drops one that's deleted",
         %{route: route, conn: conn, repo: repo} do
      Process.register(self(), :page_test_compiles)
      config_folder = Application.get_env(:data_migration, :mounted_at)
      dir = Ecto.Migrator.migrations_path(repo, config_folder)
      file = Path.join(dir, "88888888888888_compile_count.exs")
      on_exit(fn -> File.rm(file) end)

      write_migration(file, :first)
      # Lists for the HTTP render, and again once connected.
      {:ok, view, html} = live(conn, route)
      assert html =~ "compile_count"
      assert_received {:compiled, :first}

      render_click(view, "navigate", %{"action" => "list"})
      refute_received {:compiled, _version}

      write_migration(file, :second)
      render_click(view, "navigate", %{"action" => "list"})
      assert_received {:compiled, :second}
      refute_received {:compiled, _version}

      File.rm!(file)
      refute render_click(view, "navigate", %{"action" => "list"}) =~ "compile_count"
    end
  end

  # Says when it's compiled, as a module's body runs then.
  defp write_migration(file, version) do
    File.write!(file, """
    defmodule Test.DataMigrations.CompileCount do
      use Ecto.Migration
      send(:page_test_compiles, {:compiled, #{inspect(version)}})
      def change, do: :ok
    end
    """)
  end
end
