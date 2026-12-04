# Stores the market price of every asset with a price source (Asset#fetch_market_prices!). The
# assets share one market per source and one time, so those holding the same thing (bitcoin in
# three wallets) cost one request. One asset's failed lookup doesn't stop the others; the job
# fails at the end so it shows in Solid Queue.
class FetchAssetPricesJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: "asset_prices"

  def perform
    now = Time.current
    markets = Hash.new { |built, source| built[source] = source.for }

    failures = Asset.with_market.order(:id).filter_map do |asset|
      asset.fetch_market_prices!(now:, market: markets[asset.market_class])
      nil
    rescue AssetPrices::Error => e
      Rails.logger.error("[assets] prices for asset #{asset.id} failed: #{e.message}")
      "asset #{asset.id}: #{e.message}"
    end

    raise AssetPrices::Error, failures.join("; ") if failures.any?
  end
end
