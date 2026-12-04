require "test_helper"

class ReceiptTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  ZONE = Time.find_zone("Europe/Helsinki")

  setup do
    @user = users(:one)
    connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", currency: "EUR")
    @pdf = file_fixture("receipts/k_ruoka.pdf").binread
  end

  def pay(amount, on, counterparty: "K-SUPERMARKET ESIMERKKI", status: "booked")
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), status:, occurred_on: on, amount:, currency: "EUR", counterparty_name: counterparty)
  end

  test "a file sent in is kept and read in the background" do
    receipt = nil
    assert_enqueued_with(job: ReadReceiptJob) { receipt = Receipt.receive!(@pdf, user: @user, filename: "kuitti.pdf") }

    assert receipt.reading?
    assert_equal [ "kuitti.pdf", "application/pdf", @pdf.bytesize ], receipt.upload.then { [ it.filename, it.content_type, it.data.bytesize ] }
  end

  test "reading stores the merchant, the receipt and one purchase per line, with a product per name" do
    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!

    assert receipt.stored?
    assert_equal [ "K-Supermarket", "K-Supermarket Esimerkki", "K005 M012345/6789", ZONE.local(2026, 10, 3, 17, 5), BigDecimal("26.56"), "1234" ],
                 [ receipt.merchant.name, receipt.store, receipt.number, receipt.purchased_at, receipt.total, receipt.card ]
    assert_equal 9, receipt.purchases.count
    voi = receipt.purchases.find_by!(name: "Voi 200g")
    assert_equal [ 3, BigDecimal("4"), "piece", BigDecimal("2.89"), BigDecimal("11.56"), BigDecimal("1.56"), BigDecimal("10") ],
                 [ voi.position, voi.quantity, voi.unit, voi.unit_price, voi.amount, voi.discount, voi.paid ]
    assert_equal @user, voi.product.user
    assert_equal BigDecimal("26.56"), receipt.purchases.sum(&:paid)
  end

  test "products and merchants are shared between receipts, and reading again replaces the purchases" do
    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!
    receipt.read!

    assert_equal 9, receipt.purchases.count
    assert_equal 9, @user.products.count
    assert_equal 1, @user.merchants.count
  end

  test "the same file sent again is the same receipt and isn't read again" do
    first = Receipt.receive!(@pdf, user: @user)
    first.read!

    assert_no_enqueued_jobs { assert_equal first, Receipt.receive!(@pdf, user: @user) }
    assert_not_equal first, Receipt.receive!(@pdf, user: users(:two)), "another user's copy is theirs"
  end

  test "another file of a receipt already stored, such as a photo of it, is a duplicate" do
    Receipt.receive!(@pdf, user: @user).read!
    copy = Receipt.receive!("%PDF-1.4 #{"x" * 10}", user: @user)
    copy.update!(upload: ReceiptFile.new(content_type: "application/pdf", data: @pdf))

    copy.read!

    assert copy.duplicate?
    assert_empty copy.purchases
  end

  test "a receipt that can't be read is failed with the reason, and sending it again reads it again" do
    receipt = Receipt.receive!("%PDF-1.4 broken", user: @user)
    receipt.read!

    assert receipt.failed?
    assert_match "Not a readable PDF", receipt.error
    assert_enqueued_with(job: ReadReceiptJob) { Receipt.receive!("%PDF-1.4 broken", user: @user) }
    assert receipt.reload.reading?
  end

  test "only PDFs and pictures are taken in" do
    error = assert_raises(ArgumentError) { Receipt.receive!("<html>receipt</html>", user: @user) }
    assert_match "A receipt is a PDF or a picture", error.message
  end

  test "the booked payment of the total within a few days is linked" do
    pay(-26.56, Date.new(2026, 10, 2))
    pay(-26.56, Date.new(2026, 10, 3), status: "pending")
    payment = pay(-26.56, Date.new(2026, 10, 5))
    pay(-26.56, Date.new(2026, 10, 9))

    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!

    assert_equal [ payment ], receipt.bank_transactions
  end

  test "of several payments that fit, the one naming the merchant is linked, else none" do
    pay(-26.56, Date.new(2026, 10, 3), counterparty: "Other shop")
    named = pay(-26.56, Date.new(2026, 10, 4))
    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!
    assert_equal [ named ], receipt.bank_transactions

    pay(-26.56, Date.new(2026, 10, 3))
    other = Receipt.create!(user: @user, checksum: "other", status: :stored, merchant: receipt.merchant, purchased_at: receipt.purchased_at, total: receipt.total)
    pay(-26.56, Date.new(2026, 10, 4))
    other.match_transactions!
    assert_empty other.bank_transactions
  end

  test "a payment booked after the receipt was read is linked after the sync" do
    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!
    assert_empty receipt.bank_transactions

    payment = pay(-26.56, Date.new(2026, 10, 4))
    travel_to(ZONE.local(2026, 10, 5, 19)) { Receipt.match_transactions! }

    assert_equal [ payment ], receipt.bank_transactions.reload
  end

  test "another user's payment is never linked" do
    theirs = users(:two).bank_connections.create!(session_id: "t", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
      .bank_accounts.create!(uid: "acc-2", currency: "EUR")
    theirs.bank_transactions.create!(entry_reference: "x", occurred_on: Date.new(2026, 10, 3), amount: -26.56, currency: "EUR")

    receipt = Receipt.receive!(@pdf, user: @user)
    receipt.read!

    assert_empty receipt.bank_transactions
  end
end
