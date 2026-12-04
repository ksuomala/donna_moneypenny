require "test_helper"

class ReceiptsTest < ActiveSupport::TestCase
  test "the K-Ruoka app's PDF is read by its parser, without a model" do
    receipt = Receipts.read(file_fixture("receipts/k_ruoka.pdf").binread)

    assert_equal [ "K-Supermarket", "K-Supermarket Esimerkki", "K005 M012345/6789", BigDecimal("26.56"), "1234" ],
                 receipt.to_h.values_at(:merchant, :store, :number, :total, :card)
    assert_equal Receipts::KRuoka.new(file_fixture("receipts/k_ruoka.txt").read).parse.lines, receipt.lines
  end

  test "a picture, or a PDF of another shop, is read by the model" do
    ReceiptReaderStub.with do |client|
      assert_equal "Lidl", Receipts.read("\xFF\xD8\xFF\xE0 picture".b).merchant
      assert_equal "image/jpeg", client.requests.sole[:messages].sole[:content].first[:source][:media_type]
    end
  end

  test "a broken PDF isn't read" do
    assert_raises(Receipts::Error) { Receipts.read("%PDF-1.4 not really") }
  end

  test "a receipt's sums are checked: each quantity at its unit price, and the lines against the total" do
    line = Receipts::Line.new(name: "Maito 1l", quantity: BigDecimal(2), unit: "piece", unit_price: BigDecimal("1.19"), amount: BigDecimal("2.38"), discount: BigDecimal("0.38"))
    receipt = Receipts::Receipt.new(merchant: "Lidl", store: "Lidl", number: nil, purchased_at: Time.current, total: BigDecimal(2), card: nil, lines: [ line ])

    assert_equal receipt, Receipts.verify!(receipt)
    assert_equal "The lines add up to 2.0, the receipt's total is 3.0", assert_raises(Receipts::Mismatch) { Receipts.verify!(receipt.with(total: BigDecimal(3))) }.message
    assert_equal "Maito 1l: 3.0 at 1.19 isn't 2.38", assert_raises(Receipts::Mismatch) { Receipts.verify!(receipt.with(lines: [ line.with(quantity: BigDecimal(3)) ])) }.message
  end
end
