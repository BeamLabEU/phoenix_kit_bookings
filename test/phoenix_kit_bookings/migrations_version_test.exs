defmodule PhoenixKitBookings.MigrationsVersionTest do
  @moduledoc """
  How the chain reads its installed version, through core's
  `PhoenixKit.Migrations.ModuleChain`: a missing table, each marker form, a table
  without a marker, and a catalog that cannot be read. All but the last (and a
  marker of 0, which the chain never writes) are the answers the module's own
  reader gave before it moved to core, so an installed site reads the same version.
  """
  use PhoenixKitBookings.DataCase, async: false

  alias PhoenixKit.Migrations.ModuleChain.UnreadableError
  alias PhoenixKitBookings.Migrations.Schema, as: Chain
  alias PhoenixKitBookings.Test.Repo, as: VersionRepo

  @moduletag :integration

  @prefix "pk_mc_version_test"
  @table "phoenix_kit_bookings_services"

  defmodule FailingRepo do
    def query(_sql, _params, _opts \\ []), do: {:error, %RuntimeError{message: "read failed"}}
  end

  defmodule DeadRepo do
    def query(_sql, _params, _opts \\ []), do: exit(:noproc)
  end

  setup do
    VersionRepo.query!("CREATE SCHEMA #{@prefix}")
    :ok
  end

  defp create_version_table(comment) do
    VersionRepo.query!("CREATE TABLE #{@prefix}.#{@table} (id integer)")

    if comment do
      VersionRepo.query!("COMMENT ON TABLE #{@prefix}.#{@table} IS '#{comment}'")
    end
  end

  test "a schema without the version table reads 0" do
    assert Chain.migrated_version_runtime(prefix: @prefix) == 0
    assert Chain.migrated_version_runtime(%{prefix: @prefix}) == 0
  end

  for {comment, expected} <- [
        {nil, 1},
        {"bookings_schema:3", 3},
        {"bookings_schema:2", 2},
        {"bookings_schema:0", 1},
        {"bookings_schema:x", 1},
        {"bookings_schema:3 ", 1},
        {"3", 1},
        {"not a version", 1}
      ] do
    test "a version table commented #{inspect(comment)} reads #{expected}" do
      create_version_table(unquote(comment))
      assert Chain.migrated_version_runtime(prefix: @prefix) == unquote(expected)
    end
  end

  test "the test database's own install reads the current version" do
    assert Chain.migrated_version_runtime() == Chain.current_version()
  end

  test "an invalid prefix raises instead of reading 0" do
    assert_raise ArgumentError, fn -> Chain.migrated_version_runtime(prefix: "bad prefix") end
  end

  # 0 means "not installed": `mix phoenix_kit.update` answers it with a migration
  # from V1, whose rollback drops the tables.
  for repo <- [FailingRepo, DeadRepo] do
    test "a catalog #{inspect(repo)} cannot read raises instead of reading 0" do
      configured = Application.fetch_env!(:phoenix_kit, :repo)
      on_exit(fn -> Application.put_env(:phoenix_kit, :repo, configured) end)
      Application.put_env(:phoenix_kit, :repo, unquote(repo))

      assert_raise UnreadableError, fn -> Chain.migrated_version_runtime() end
    end
  end
end
