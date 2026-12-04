# How much of an asset is held from a day on, until the next one logged.
class AssetQuantity < ApplicationRecord
  belongs_to :asset

  validates :on, presence: true, uniqueness: { scope: :asset_id }
  validates :quantity, presence: true, numericality: { greater_than_or_equal_to: 0 }
end
