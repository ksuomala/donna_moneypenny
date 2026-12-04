# What one unit of an asset was worth in euros at a time: logged by hand (manual) or fetched
# from the asset's price source (market).
class AssetPrice < ApplicationRecord
  belongs_to :asset

  enum :source, { manual: "manual", market: "market" }

  validates :at, presence: true, uniqueness: { scope: :asset_id }
  validates :price, presence: true, numericality: { greater_than_or_equal_to: 0 }
end
