require "test_helper"

class BankTransactions::SubscriptionsTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = connection.bank_accounts.create!(uid: "acc-1", currency: "EUR")
    @today = Date.new(2026, 12, 1)
  end

  def paid(counterparty, amount, *days, **attributes)
    days.each do |on|
      @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), occurred_on: Date.iso8601(on), amount:, currency: "EUR",
                                         counterparty_name: counterparty, **attributes)
    end
  end

  def detect(**options) = BankTransactions::Subscriptions.detect!(@user, today: @today, **options)

  test "creates a subscription for payments that come a month apart, with the usual amount" do
    paid("Streaming Co", -12.99, "2026-09-05", "2026-10-05")
    paid("STREAMING CO", -13.99, "2026-11-05")
    { "2026-08-14" => -60, "2026-09-16" => -75, "2026-10-13" => -82, "2026-11-15" => -70 }.each { |on, amount| paid("Power Oy", amount, on) }
    paid("K-Market", -23.40, "2026-10-01", "2026-10-03", "2026-10-20", "2026-11-02", "2026-11-09")
    paid("Gym", -39, "2026-10-01", "2026-11-01")
    paid("Employer", 3_000, "2026-09-15", "2026-10-15", "2026-11-15")
    paid("Ancient Co", -5, "2025-08-01", "2025-09-01", "2025-10-01")
    paid("Bank", -500, "2026-09-02", "2026-10-02", "2026-11-02", transaction_category: @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true))

    assert_equal [ [ "Power Oy", 75 ], [ "STREAMING CO", BigDecimal("12.99") ] ], detect(dry_run: true).map { |s| [ s.name, s.amount ] }.sort
    assert_empty @user.subscriptions

    assert_equal 2, detect.size
    assert_equal [ "Power Oy", "STREAMING CO" ], @user.subscriptions.order(:name).pluck(:name)
    assert_empty detect, "found again"
  end

  test "payments to one counterparty with their own repeating references are separate, and a stopped one is still found" do
    [ "12345", "67890" ].each { |reference| paid("Housing Oy", -280, "2026-04-07", "2026-05-05", "2026-06-05", "2026-07-06", reference_number: reference) }

    found = detect.sort_by(&:name)

    assert_equal [ [ "Housing Oy …2345", "12345" ], [ "Housing Oy …7890", "67890" ] ], found.map { |s| [ s.name, s.reference ] }
    assert found.all? { |subscription| subscription.status(@today).missing? }
    assert_equal [ Date.new(2026, 8, 6) ], found.map { |subscription| subscription.status(@today).expected_on }.uniq
  end

  test "leaves alone what a subscription already covers, also one switched off" do
    paid("Streaming Co", -12.99, "2026-09-05", "2026-10-05", "2026-11-05")
    @user.subscriptions.create!(name: "Films", counterparty: "streaming", amount: 10, active: false)

    assert_empty detect
  end
end
