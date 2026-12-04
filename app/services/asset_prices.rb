# Where an asset's market price comes from: Asset#price_source is a key of SOURCES. A source
# answers price_at(time, **params) and prices(from:, to:, **params) in euros, taking the params
# it names in PARAMS (e.g. the coin), which each asset keeps in price_source_params. MAX_HISTORY
# is how far back it goes.
module AssetPrices
  Error = Class.new(StandardError)

  SOURCES = { "coingecko" => Coingecko }.freeze
end
