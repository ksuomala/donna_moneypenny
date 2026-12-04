# Shop receipts read into what was bought. A receipt arrives as the file a shop's app gives or
# as a photo: the K-Ruoka app's PDF has its own parser (Receipts::KRuoka), everything else is
# read by a model (Receipts::Reader). Either way the result is a Receipt whose sums hold.
module Receipts
  # Raised for a receipt that can't be read in full: nothing of it is used then.
  Error = Class.new(StandardError)
  # The receipt was read, but its numbers contradict each other.
  Mismatch = Class.new(Error)

  # One product on a receipt. quantity is in unit ("piece", "kg" or "l") at unit_price; amount
  # is the price printed for the line and discount what came off it, so paid is what it cost.
  Line = Data.define(:name, :quantity, :unit, :unit_price, :amount, :discount) do
    def paid = amount - discount
  end

  # merchant is the chain (or the shop, where every shop is its own: K-Market Masala), store
  # the shop as it names itself, number the receipt's own number there, card the last digits
  # of the card that paid (nil without one). total is what was paid: the lines add up to it.
  Receipt = Data.define(:merchant, :store, :number, :purchased_at, :total, :card, :lines)

  PDF_TYPE = "application/pdf".freeze
  TIME_ZONE = "Europe/Helsinki".freeze

  # The receipt in a file's bytes.
  def self.read(data, content_type: Marcel::MimeType.for(StringIO.new(data)))
    if content_type == PDF_TYPE
      text = pdf_text(data)
      return KRuoka.new(text).parse if KRuoka.reads?(text)
    end

    Reader.new.read(data, content_type:)
  end

  def self.pdf_text(data)
    PDF::Reader.new(StringIO.new(data)).pages.map(&:text).join("\n")
  rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError => e
    raise Error, "Not a readable PDF: #{e.message}"
  end

  # The receipt, once every quantity times its unit price is the line's price (to the cent the
  # till rounds) and the lines add up to the total.
  def self.verify!(receipt)
    receipt.lines.each do |line|
      next if (line.quantity * line.unit_price - line.amount).abs <= BigDecimal("0.01")

      raise Mismatch, "#{line.name}: #{line.quantity.to_s("F")} at #{line.unit_price.to_s("F")} isn't #{line.amount.to_s("F")}"
    end
    paid = receipt.lines.sum(BigDecimal(0), &:paid)
    raise Mismatch, "The lines add up to #{paid.to_s("F")}, the receipt's total is #{receipt.total.to_s("F")}" if paid != receipt.total

    receipt
  end
end
