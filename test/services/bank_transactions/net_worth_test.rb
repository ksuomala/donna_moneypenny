require "test_helper"

class BankTransactions::NetWorthTest < ActiveSupport::TestCase
  test "subtracts loans and card debt once from bank and manual account assets" do
    user = users(:one)
    connection = user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    account = connection.bank_accounts.create!(uid: "checking", currency: "EUR")
    account.balances.create!(on: Date.new(2026, 11, 1), booked: 1000)
    account.bank_transactions.create!(entry_reference: "spend", status: "booked", occurred_on: Date.new(2026, 11, 2), amount: -50, currency: "EUR")

    cash = ManualAccount.create!(user:, name: "Cash", currency: "EUR")
    cash.record_balance!(on: Date.new(2026, 11, 1), balance: 200)
    cash.record!(on: Date.new(2026, 11, 2), amount: -20)

    loan = user.loans.create!(name: "Mortgage", creditor: "Nordea")
    loan.balances.create!(on: Date.new(2026, 11, 1), balance: 400)
    card = CreditCard.create!(bank_connection: connection, uid: "card", currency: "EUR")
    card.balances.create!(on: Date.new(2026, 11, 1), booked: -100)

    net_worth = BankTransactions::NetWorth.new(users: [ user ])
    before_transaction = net_worth.call(at: Time.find_zone("Europe/Helsinki").local(2026, 11, 1, 12))
    result = net_worth.call(at: Time.find_zone("Europe/Helsinki").local(2026, 11, 2, 12))

    assert_equal BigDecimal("1200"), before_transaction.assets
    assert_equal BigDecimal("700"), before_transaction.amount
    assert_equal BigDecimal("1130"), result.assets
    assert_equal BigDecimal("500"), result.liabilities
    assert_equal BigDecimal("630"), result.amount
    assert_equal 0, result.unknown_balance_count
  end

  test "assets count at what was held and its price on the day; one without a price is excluded" do
    user = users(:one)
    zone = Time.find_zone("Europe/Helsinki")
    car = user.assets.create!(name: "Car")
    car.record!(at: zone.local(2026, 10, 1), quantity: 1, price: 12_000)
    car.record!(at: zone.local(2026, 11, 2), price: 11_000)
    boat = user.assets.create!(name: "Boat")
    boat.record!(at: zone.local(2026, 11, 1), quantity: 1)
    users(:two).assets.create!(name: "Plane").record!(at: zone.local(2026, 10, 1), quantity: 1, price: 900_000)

    net_worth = BankTransactions::NetWorth.new(users: [ user ])

    assert_equal [ 0, 0 ], net_worth.call(at: zone.local(2026, 9, 30, 12)).then { [ it.assets, it.unknown_balance_count ] }
    assert_equal [ 12_000, 0 ], net_worth.call(at: zone.local(2026, 10, 15, 12)).then { [ it.assets, it.unknown_balance_count ] }
    assert_equal [ 11_000, 1 ], net_worth.call(at: zone.local(2026, 11, 2, 12)).then { [ it.amount, it.unknown_balance_count ] }
  end

  test "counts accounts without a known balance as excluded" do
    user = users(:one)
    user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
      .bank_accounts.create!(uid: "checking", currency: "EUR")

    result = BankTransactions::NetWorth.new(users: [ user ]).call

    assert_equal BigDecimal("0"), result.amount
    assert_equal 1, result.unknown_balance_count
  end

  test "history compares net worth at one, three, six and twelve months ago" do
    user = users(:one)
    connection = user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    account = connection.bank_accounts.create!(uid: "checking", currency: "EUR")
    account.balances.create!(on: Date.new(2025, 11, 12), booked: 100)
    account.balances.create!(on: Date.new(2026, 10, 12), booked: 130)
    account.balances.create!(on: Date.new(2026, 11, 12), booked: 150)
    at = Time.find_zone("Europe/Helsinki").local(2026, 11, 12, 12)

    history = BankTransactions::NetWorthHistory.new(users: [ user ]).call(at:)

    assert_equal [ 100, 100, 100, 130, 150 ], history.points.map(&:amount)
    assert_equal [ "1 month", "Quarter", "6 months", "12 months" ], history.changes.map(&:label)
    assert_equal [ 20, 50, 50, 50 ], history.changes.map(&:amount)
  end
end
