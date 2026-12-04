# One product line of a receipt: how much of the product was bought, at what price, and what
# came off it. position is the line's place on the receipt.
class Purchase < ApplicationRecord
  belongs_to :receipt
  belongs_to :product

  validates :name, :unit, presence: true

  def paid = amount - discount
end
