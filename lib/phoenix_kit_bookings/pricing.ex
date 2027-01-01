defmodule PhoenixKitBookings.Pricing do
  @moduledoc """
  Total computation for a booking request: `price × price_per units`.

  - `"booking"` — flat price regardless of length (any time unit)
  - `"hour"` — minute services; fractional hours price proportionally
  - `"day"` / `"night"` — date services; units = `Date.diff(ends, starts)`

  A `price_per` that doesn't fit the range shape (e.g. `"hour"` on a
  nightly service) degrades to the flat price rather than guessing.
  Returns `nil` for unpriced services — bookings then carry no total.
  """

  use Gettext, backend: PhoenixKitBookings.Gettext

  alias BeamLabCountries.Formats
  alias PhoenixKitBookings.Schemas.{PriceOption, Service}

  @doc """
  Total at a price option: the option's price, per the option's `price_per`
  (nil = the service's). A nil option is the service's own price.
  """
  def total(service, range, nil), do: total(service, range)

  def total(%Service{} = service, range, %PriceOption{} = option) do
    total(apply_option(service, option), range)
  end

  @doc "The service as priced by `option` (nil = unchanged)."
  def apply_option(%Service{} = service, nil), do: service

  def apply_option(%Service{} = service, %PriceOption{price: price, price_per: per}) do
    %{service | price: price, price_per: per || service.price_per}
  end

  @doc "Total for the validated range, or nil when the service is unpriced."
  def total(%Service{price: nil}, _range), do: nil

  def total(
        %Service{price: price, price_per: "hour"},
        {%DateTime{} = starts_at, %DateTime{} = ends_at}
      ) do
    minutes = div(DateTime.diff(ends_at, starts_at, :second), 60)

    price
    |> Decimal.mult(minutes)
    |> Decimal.div(60)
    |> Decimal.round(2)
  end

  def total(
        %Service{price: price, price_per: per},
        {:dates, %Date{} = starts_on, %Date{} = ends_on}
      )
      when per in ["day", "night"] do
    price
    |> Decimal.mult(Date.diff(ends_on, starts_on))
    |> Decimal.round(2)
  end

  # Flat price — also the degrade path for shape-mismatched price_per.
  def total(%Service{price: price}, _range), do: Decimal.round(price, 2)

  @doc """
  An amount as the page's language writes it (`PhoenixKitWeb.Gettext`'s locale,
  which core sets for a page and a mail): `"€1,234.50"`, et `"1234,50 €"`, with
  a no-break space; nil for nil. A language without formats of its own is
  written as English.

  The currency is whatever the admin typed: one the library does not know is
  written as it is stored (`"5.00 XYZ"`). Decimals are the currency's own, and a
  stored fraction is never rounded away (`"¥5,000"`, but `"¥1,234.5"`).
  """
  def format(nil, _currency), do: nil

  def format(%Decimal{} = amount, currency) do
    opts = [currency: currency, max_decimals: 2]
    locale = Gettext.get_locale(PhoenixKitWeb.Gettext)

    Formats.format_currency({:locale, locale}, amount, opts) ||
      Formats.format_currency({:locale, "en"}, amount, opts) ||
      "#{amount |> Decimal.round(2) |> Decimal.to_string(:normal)} #{currency}"
  end

  @doc """
  One-line price tag for a service (\"€45.00 / hour\"), nil when unpriced.
  A `price_per` that doesn't fit the service's shape shows the flat amount,
  as `total/2` charges it.
  """
  def tag(%Service{price: nil}), do: nil

  def tag(%Service{} = service) do
    amount = format(service.price, service.currency)

    case {service.price_per, service.time_unit} do
      {"hour", "minutes"} ->
        gettext("%{amount} / hour", amount: amount)

      {"day", unit} when unit in ["day", "night"] ->
        gettext("%{amount} / day", amount: amount)

      {"night", unit} when unit in ["day", "night"] ->
        gettext("%{amount} / night", amount: amount)

      _ ->
        amount
    end
  end
end
