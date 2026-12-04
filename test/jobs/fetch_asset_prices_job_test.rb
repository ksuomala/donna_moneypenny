require "test_helper"

class FetchAssetPricesJobTest < ActiveJob::TestCase
  # Knows every coin but one.
  class PickyMarket < MarketPricesStub
    def prices(from:, to:, coin:)
      raise AssetPrices::Error, "coin not found" if coin == "nocoin"

      super
    end
  end

  # The real source over a canned API, counting the requests of every instance.
  class CountedCoingecko < AssetPrices::Coingecko
    cattr_accessor :requests, default: []

    private

    def get(path, params)
      requests << path
      { "prices" => [ [ params[:to] * 1000, path.include?("ethereum") ? 2_000 : 60_000 ] ] }
    end
  end

  test "assets holding the same thing ask the market once between them" do
    original = AssetPrices::Coingecko.factory
    wallets = %w[Exchange Wallet].map { |name| Asset.create!(name: "Bitcoin #{name}", price_source: "coingecko", price_source_params: { "coin" => "bitcoin" }) }
    wallets.each { |wallet| wallet.record!(at: 10.days.ago, quantity: "0.1") }
    ether = Asset.create!(name: "Ether", price_source: "coingecko", price_source_params: { "coin" => "ethereum" })
    CountedCoingecko.requests.clear

    AssetPrices::Coingecko.factory = -> { CountedCoingecko.new }
    FetchAssetPricesJob.perform_now

    # The days since the wallets were first held and the price now, then the other coin's price now.
    assert_equal %w[bitcoin bitcoin ethereum].map { |coin| "coins/#{coin}/market_chart/range" }, CountedCoingecko.requests
    assert_equal [ [ 60_000 ], [ 60_000 ], [ 2_000 ] ], [ *wallets, ether ].map { |asset| asset.prices.market.pluck(:price).uniq }
    assert_equal wallets.first.prices.pluck(:at), wallets.last.prices.pluck(:at)
  ensure
    AssetPrices::Coingecko.factory = original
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
