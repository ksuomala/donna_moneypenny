require "test_helper"

class FetchAssetPricesJobTest < ActiveJob::TestCase
  # Knows every coin but one.
  class PickyMarket < MarketPricesStub
    def prices(from:, to:, coin:)
      raise AssetPrices::Error, "coin not found" if coin == "nocoin"

      super
    end
  end

  test "stores the market price of every asset with a source; one failing doesn't stop the others" do
    car = Asset.create!(name: "Car")
    broken = Asset.create!(name: "Nocoin", price_source: "coingecko", price_source_params: { "coin" => "nocoin" })
    bitcoin = Asset.create!(name: "Bitcoin", price_source: "coingecko", price_source_params: { "coin" => "bitcoin" })

    MarketPricesStub.with(PickyMarket.new({ 10.minutes.ago => 60_000 })) do
      error = assert_raises(AssetPrices::Error) { FetchAssetPricesJob.perform_now }
      assert_equal "asset #{broken.id}: coin not found", error.message
    end

    assert_equal [ 60_000 ], bitcoin.prices.market.pluck(:price)
    assert_empty broken.prices
    assert_empty car.prices
  end
end
