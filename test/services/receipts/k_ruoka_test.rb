require "test_helper"

class Receipts::KRuokaTest < ActiveSupport::TestCase
  setup do
    @text = file_fixture("receipts/k_ruoka.txt").read
  end

  def parse(text = @text) = Receipts::KRuoka.new(text).parse

  def line(name) = parse.lines.find { it.name == name }.then { [ it.quantity, it.unit, it.unit_price, it.amount, it.discount, it.paid ] }

  test "reads the shop, the receipt's number and time, the total and the card" do
    receipt = parse

    assert_equal "K-Supermarket", receipt.merchant
    assert_equal "K-Supermarket Esimerkki", receipt.store
    assert_equal "K005 M012345/6789", receipt.number
    assert_equal Time.find_zone("Europe/Helsinki").local(2026, 10, 3, 17, 5), receipt.purchased_at
    assert_equal BigDecimal("26.56"), receipt.total
    assert_equal "1234", receipt.card
  end

  test "a chain's shops are one merchant, but every K-Market is its own" do
    assert_equal "K-Citymarket", parse(@text.sub("K-Supermarket Esimerkki", "K-Citymarket Esimerkki")).merchant
    assert_equal "K-Market Esimerkki", parse(@text.sub("K-Supermarket Esimerkki", "K-Market Esimerkki")).merchant
  end

  test "reads every product up to the total, in the receipt's order" do
    assert_equal [ "Kahvi 500g", "Tomaatti kg", "Maito 1l", "Voi 200g", "Suklaa 200g", "Karkkipussi 220g", "Leipä 500g", "Pullopantti 0,40", "Palautus" ],
                 parse.lines.map(&:name)
  end

  test "a product is one piece at its price unless a quantity follows it" do
    assert_equal [ 1, "piece", BigDecimal("2.49"), BigDecimal("2.49"), 0, BigDecimal("2.49") ], line("Leipä 500g")
    assert_equal [ BigDecimal("0.5"), "kg", BigDecimal("4.2"), BigDecimal("2.1"), 0, BigDecimal("2.1") ], line("Tomaatti kg")
    assert_equal [ 2, "piece", BigDecimal("1.19"), BigDecimal("2.38"), 0, BigDecimal("2.38") ], line("Maito 1l")
    assert_equal [ 1, "piece", BigDecimal("0.4"), BigDecimal("0.4"), 0, BigDecimal("0.4") ], line("Pullopantti 0,40")
  end

  test "a discount comes off the product before it" do
    assert_equal [ 1, "piece", BigDecimal("6.49"), BigDecimal("6.49"), 1, BigDecimal("5.49") ], line("Kahvi 500g")
  end

  test "a batch offer's discount is shared by the products under it, by their prices" do
    assert_equal [ 4, "piece", BigDecimal("2.89"), BigDecimal("11.56"), BigDecimal("1.56"), 10 ], line("Voi 200g")
    assert_equal [ BigDecimal("0.66"), BigDecimal("2.33") ], line("Suklaa 200g").last(2)
    assert_equal [ BigDecimal("0.62"), BigDecimal("2.17") ], line("Karkkipussi 220g").last(2)
    assert_equal 0, parse.lines.find { it.name == "Leipä 500g" }.discount, "the product after the offer isn't part of it"
  end

  test "money given back is a line with a negative price" do
    assert_equal [ 1, "piece", BigDecimal("-0.8"), BigDecimal("-0.8"), 0, BigDecimal("-0.8") ], line("Palautus")
  end

  test "a receipt whose lines don't add up to its total isn't read" do
    error = assert_raises(Receipts::Error) { parse(@text.sub("Leipä 500g                            2,49", "Leipä 500g                            2,59")) }
    assert_equal "The lines add up to 26.66, the receipt's total is 26.56", error.message
  end

  test "a receipt with a line of a kind not seen before isn't read" do
    error = assert_raises(Receipts::Error) { parse(@text.sub("Leipä 500g", "KAMPANJA 3 FOR 2\nLeipä 500g")) }
    assert_equal "Can't read the line: KAMPANJA 3 FOR 2", error.message
  end

  test "a quantity that doesn't give the line's price isn't read" do
    error = assert_raises(Receipts::Error) { parse(@text.sub("0,500 KG         4,20 €/KG", "0,800 KG         4,20 €/KG")) }
    assert_equal "Tomaatti kg: 0.8 at 4.2 isn't 2.1", error.message
  end

  test "something that isn't a K-Ruoka receipt isn't read" do
    assert_not Receipts::KRuoka.reads?("Invoice 12345\nTotal 10,00")
    assert_raises(Receipts::Error) { parse("Invoice 12345\nTotal 10,00") }
    assert_raises(Receipts::Error) { parse("") }
    assert_raises(Receipts::Error) { parse(@text.sub(/^YHTEENSÄ\s+26,56$/, "")) }
  end
end
