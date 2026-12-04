# Stores the market price of every asset with a price source (Asset#fetch_market_prices!). One
# asset's failed lookup doesn't stop the others; the job fails at the end so it shows in Solid
# Queue.
class FetchAssetPricesJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: "asset_prices"

  def perform
    failures = Asset.with_market.order(:id).filter_map do |asset|
      asset.fetch_market_prices!
      nil
    rescue AssetPrices::Error => e
      Rails.logger.error("[assets] prices for asset #{asset.id} failed: #{e.message}")
      "asset #{asset.id}: #{e.message}"
    end

    raise AssetPrices::Error, failures.join("; ") if failures.any?
  end
end
