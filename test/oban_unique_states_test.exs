defmodule PhoenixKitBookings.ObanUniqueStatesTest do
  @moduledoc """
  Every unique worker of the module writes its states out, without `suspended`.

  Oban's default states include `suspended`, which an Oban schema older than
  version 14 does not have: there the insert of such a job fails, and for the
  feed sync that is every hourly run. Core holds its own workers to the same rule.
  """
  use ExUnit.Case, async: true

  test "no unique worker names a state an older Oban schema does not have" do
    {:ok, modules} = :application.get_key(:phoenix_kit_bookings, :modules)

    workers =
      for module <- modules,
          Code.ensure_loaded?(module),
          Oban.Worker in Keyword.get(module.module_info(:attributes), :behaviour, []),
          unique <- [module.__opts__()[:unique]],
          unique != nil,
          do: {module, unique}

    assert workers != []

    assert [] ==
             for(
               {module, unique} <- workers,
               not is_list(unique[:states]) or :suspended in unique[:states],
               do: module
             )
  end
end
