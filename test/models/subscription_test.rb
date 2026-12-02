require "test_helper"

class SubscriptionTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", currency: "EUR")
    @streaming = @user.subscriptions.create!(name: "Streaming", counterparty: "streaming co", amount: 12.99)
  end

  def paid(counterparty, on, amount = -12.99, **attributes)
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), occurred_on: Date.iso8601(on), amount:, currency: "EUR",
                                       counterparty_name: counterparty, **attributes)
  end

  test "its payments are the booked money out to the counterparty, by the reference when it has one" do
    fee = @user.subscriptions.create!(name: "Apartment A fee", counterparty: "Housing Oy", reference: "0000 12345", amount: 280)
    older = paid("Streaming Co", "2026-09-05")
    latest = paid("STREAMING CO  Helsinki", "2026-10-05")
    paid("Streaming Co", "2026-10-06", 12.99)
    paid("Streaming Co", "2026-10-07", status: "pending")
    paid("K-Market", "2026-10-08")
    ours = paid("Housing Oy", "2026-10-05", -280, reference_number: "12345")
    paid("Housing Oy", "2026-10-05", -280, reference_number: "67890")

    assert_equal [ latest, older ], @streaming.payments
    assert_equal [ ours ], fee.payments
  end

  test "the next payment is expected a month after the last, and is missing a week late" do
    status = @streaming.status(Date.new(2026, 11, 13))
    assert_nil status.expected_on
    assert_not status.missing?, "nothing to miss before a first payment"

    paid("Streaming Co", "2026-10-05")

    status = @streaming.status(Date.new(2026, 11, 12))
    assert_equal Date.new(2026, 11, 5), status.expected_on
    assert_not status.missing?
    assert @streaming.status(Date.new(2026, 11, 13)).missing?
  end
end
