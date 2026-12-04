require "test_helper"

class AssetPrices::CoingeckoTest < ActiveSupport::TestCase
  # Answers every request with the canned body and records what was asked.
  class CannedCoingecko < AssetPrices::Coingecko
    attr_reader :requests

    def initialize(body)
      @body = body
      @requests = []
    end

    private

    def get(path, params)
      @requests << [ path, params ]
      @body
    end
  end

  test "prices asks for the coin's euro prices in the range and returns them by time" do
    seven, eight = Time.utc(2026, 12, 2, 19), Time.utc(2026, 12, 2, 20)
    source = CannedCoingecko.new({ "prices" => [ [ seven.to_i * 1000, 54_985.494406 ], [ eight.to_i * 1000, 54_539.35 ] ] })

    prices = source.prices(from: seven, to: eight + 1.hour, coin: "bitcoin")

    assert_equal({ seven => BigDecimal("54985.494406"), eight => BigDecimal("54539.35") }, prices)
    assert_equal [ [ "coins/bitcoin/market_chart/range", { vs_currency: "eur", from: seven.to_i, to: (eight + 1.hour).to_i } ] ], source.requests
  end

  test "the price at a time is the latest one in the hours before it" do
    seven, eight = Time.utc(2026, 12, 2, 19), Time.utc(2026, 12, 2, 20)
    source = CannedCoingecko.new({ "prices" => [ [ eight.to_i * 1000, 54_539.35 ], [ seven.to_i * 1000, 54_985.49 ] ] })

    assert_equal BigDecimal("54539.35"), source.price_at(eight + 30.minutes, coin: "bitcoin")
    assert_equal({ vs_currency: "eur", from: (eight - 150.minutes).to_i, to: (eight + 30.minutes).to_i }, source.requests.first.last)
    assert_nil CannedCoingecko.new({ "prices" => [] }).price_at(eight, coin: "bitcoin")
  end

  test "the same prices are asked for once" do
    source = CannedCoingecko.new({ "prices" => [ [ Time.utc(2026, 12, 2, 20).to_i * 1000, 54_539.35 ] ] })

    2.times { assert_equal BigDecimal("54539.35"), source.price_at(Time.utc(2026, 12, 2, 20, 30), coin: "bitcoin") }
    source.price_at(Time.utc(2026, 12, 2, 20, 30), coin: "ethereum")

    assert_equal %w[coins/bitcoin/market_chart/range coins/ethereum/market_chart/range], source.requests.map(&:first)
  end

  test "a response without prices is an error" do
    error = assert_raises(AssetPrices::Error) { CannedCoingecko.new({ "status" => "odd" }).prices(from: 1.day.ago, to: Time.current, coin: "bitcoin") }
    assert_match "Unexpected CoinGecko response for bitcoin", error.message
  end
end
