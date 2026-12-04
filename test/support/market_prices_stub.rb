# A stand-in for the CoinGecko price source in tests: serves canned prices ({ Time => price })
# and records the ranges asked for, instead of calling the API.
class MarketPricesStub < AssetPrices::Coingecko
  attr_reader :requests

  def initialize(prices = {}, raises: nil)
    @prices = prices
    @raises = raises
    @requests = []
  end

  def prices(from:, to:, coin:)
    raise @raises if @raises

    @requests << [ coin, from, to ]
    @prices.select { |at, _| (from..to).cover?(at) }.transform_values { |price| BigDecimal(price.to_s) }
  end

  def self.with(stub = new)
    original = AssetPrices::Coingecko.factory
    AssetPrices::Coingecko.factory = -> { stub }
    yield stub
  ensure
    AssetPrices::Coingecko.factory = original
  end
end
