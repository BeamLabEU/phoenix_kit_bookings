defmodule PhoenixKitBookings.MixProject do
  use Mix.Project

  @version "0.5.0"
  @source_url "https://github.com/BeamLabEU/phoenix_kit_bookings"

  def project do
    [
      app: :phoenix_kit_bookings,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),

      # Hex
      description:
        "Universal booking module for PhoenixKit — day/night stays, fixed slots, " <>
          "and free-form reservations in one configurable model",
      package: package(),

      # Dialyzer
      dialyzer: [plt_add_apps: [:phoenix_kit], ignore_warnings: ".dialyzer_ignore.exs"],

      # Docs
      name: "PhoenixKitBookings",
      source_url: @source_url,
      docs: docs()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :phoenix_kit]
    ]
  end

  # test/support/ is compiled only in :test so DataCase and TestRepo
  # don't leak into the published package.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp aliases do
    [
      quality: ["format", "credo --strict", "dialyzer"],
      "quality.ci": ["format --check-formatted", "credo --strict", "dialyzer"],
      precommit: [
        "compile --force --warnings-as-errors",
        "deps.unlock --check-unused",
        # Scan for retired Hex deps. Run via `cmd` so Hex bootstraps in a fresh
        # process — the hex.* archive tasks aren't resolvable via Mix.Task.run
        # inside an alias.
        "cmd mix hex.audit",
        "quality.ci"
      ],
      "test.setup": [
        "ecto.create --quiet -r PhoenixKitBookings.Test.Repo"
      ],
      "test.reset": [
        "ecto.drop --quiet -r PhoenixKitBookings.Test.Repo",
        "test.setup"
      ]
    ]
  end

  # phoenix_kit deps resolve from Hex by default. For cross-repo work against a
  # local checkout, export <APP>_PATH — e.g. PHOENIX_KIT_PATH=../phoenix_kit or
  # PHOENIX_LIVE_CALENDAR_PATH=../phoenix_live_calendar. Unset => the published
  # pin, so mix hex.publish is unaffected.
  defp pk_dep(app, requirement, opts \\ []) do
    env_var = String.upcase(Atom.to_string(app)) <> "_PATH"

    case System.get_env(env_var) do
      nil when opts == [] -> {app, requirement}
      nil -> {app, requirement, opts}
      path -> {app, [path: path, override: true] ++ opts}
    end
  end

  defp deps do
    [
      # PhoenixKit provides the Module behaviour, Settings, Scope, Activity and the
      # slug changeset glue.
      #
      # 3.15.0 is the floor (the ecosystem-wide minimum core), the ceiling is open
      # through core 3.x.
      # The compound form is on purpose. Core MINORS must stay admitted: a
      # requirement that excludes one, as a three-segment `~>` does, breaks
      # `mix deps.get` for every host running this module beside that core, and
      # the breakage lands only on consumers. Core majors are not assumed
      # compatible. `core_pin_conformance_test.exs` guards this.
      pk_dep(:phoenix_kit, ">= 3.15.0 and < 4.0.0"),

      # `Pricing.format/2`: amounts as each language writes them. Already in the
      # tree through core; named here because the module calls it directly and
      # needs more than core 3.15.0's floor (`{:locale, code}` is 2.2.0).
      pk_dep(:beamlab_countries, "~> 2.2 and >= 2.2.1"),

      # The booking rules engine (BookingConfig / Availability / Constraints /
      # TimeSlots) and calendar UI components.
      pk_dep(:phoenix_live_calendar, "~> 0.5"),

      # The iCal feed fetch (ICalImport.HTTPFetcher) connects to the address it
      # checked; core already depends on it.
      {:mint, "~> 1.6"},

      # LiveView is needed for the admin and public pages.
      {:phoenix_live_view, "~> 1.1"},

      # The module's own translation backend (PhoenixKitBookings.Gettext) and
      # every `use Gettext` compile against it; core's requirement is the same.
      {:gettext, "~> 1.0"},

      # Docs
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},

      # Code quality
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},

      # HTML parser for Phoenix.LiveViewTest
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv .formatter.exs mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "PhoenixKitBookings",
      source_ref: "#{@version}"
    ]
  end
end
