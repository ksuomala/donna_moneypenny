# Where things are bought: a chain whose shops are alike (K-Citymarket, Lidl), or a single shop
# that is its own (K-Market Masala). Created from the receipts as they come in.
class Merchant < ApplicationRecord
  include OwnedByUser

  has_many :receipts, dependent: :restrict_with_error

  normalizes :name, with: ->(name) { name.squish }

  validates :name, presence: true, uniqueness: { scope: :user_id }
end
