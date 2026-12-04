# Something bought, by the name a receipt prints for it. The same thing bought at two
# merchants is two products until they print the same name.
class Product < ApplicationRecord
  include OwnedByUser

  has_many :purchases, dependent: :restrict_with_error

  normalizes :name, with: ->(name) { name.squish }

  validates :name, presence: true, uniqueness: { scope: :user_id }
end
