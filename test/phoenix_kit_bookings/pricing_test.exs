defmodule PhoenixKitBookings.PricingTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBookings.Pricing
  alias PhoenixKitBookings.Schemas.Service

  @nbsp "\u00A0"

  defp format_in(locale, amount, currency) do
    Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
      Pricing.format(Decimal.new(amount), currency)
    end)
  end

  describe "format/2" do
    test "writes an amount as the page's language does" do
      assert format_in("en", "12345.5", "EUR") == "€12,345.50"
      assert format_in("et", "12345.5", "EUR") == "12#{@nbsp}345,50#{@nbsp}€"
      assert format_in("ru", "12345.5", "EUR") == "12#{@nbsp}345,50#{@nbsp}€"
    end

    test "a language without formats of its own is written as English" do
      assert format_in("xx", "80", "EUR") == "€80.00"
    end

    test "uses the currency's own decimals without rounding a stored fraction away" do
      assert format_in("en", "5000.00", "JPY") == "¥5,000"
      assert format_in("en", "1234.50", "JPY") == "¥1,234.5"
      assert format_in("en", "5.00", "KWD") == "KWD#{@nbsp}5.000"
    end

    test "reads a currency in any case, and keeps one it does not know as typed" do
      assert format_in("en", "80", "eur") == "€80.00"
      assert format_in("et", "80", "points") == "80.00 points"
      assert format_in("en", "80", "") == "80.00 "
    end

    test "no amount is nil" do
      assert Pricing.format(nil, "EUR") == nil
    end
  end

  test "the price tag's amount and unit are both in the page's language" do
    service = %Service{
      price: Decimal.new("45"),
      currency: "EUR",
      price_per: "hour",
      time_unit: "minutes"
    }

    tag =
      Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
        Gettext.with_locale(PhoenixKitBookings.Gettext, "et", fn -> Pricing.tag(service) end)
      end)

    assert tag == "45,00#{@nbsp}€ / tund"
  end
end
