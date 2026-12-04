# Shop receipts read into what was bought, whichever shop's parser read them.
module Receipts
  # Raised for a receipt a parser can't read in full: nothing of it is used then.
  Error = Class.new(StandardError)

  # One product on a receipt. quantity is in unit ("piece" or "kg") at unit_price; amount is
  # the price printed for the line and discount what came off it, so paid is what it cost.
  Line = Data.define(:name, :quantity, :unit, :unit_price, :amount, :discount) do
    def paid = amount - discount
  end

  # store is the shop as it names itself, number the receipt's own number there, card the last
  # digits of the card that paid (nil without one). total is what was paid: the lines add up to it.
  Receipt = Data.define(:store, :number, :purchased_at, :total, :card, :lines)
end
