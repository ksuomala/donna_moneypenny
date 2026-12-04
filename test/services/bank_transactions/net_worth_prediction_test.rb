require "test_helper"

class BankTransactions::NetWorthPredictionTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = @connection.bank_accounts.create!(uid: "checking", currency: "EUR")
    @account.balances.create!(on: Date.new(2026, 12, 1), booked: 10_000)
    @salary = @user.transaction_categories.create!(name: "Salary", kind: :income)
    @loans = @user.transaction_categories.create!(name: "Loans", exclude_from_stats: true)
    { "2026-09-15" => 1_000, "2026-10-15" => 2_000, "2026-11-16" => 3_000 }.each { |on, amount| moved(on, amount, category: @salary) }
    @at = Time.find_zone("Europe/Helsinki").local(2026, 12, 10, 12)
  end

  def moved(on, amount, category: @loans, loan: nil)
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), status: "booked", occurred_on: Date.iso8601(on), amount:, currency: "EUR",
                                       transaction_category: category, loan:)
  end

  def loan(name, balance, on: "2026-12-01", **attributes)
    @user.loans.create!(name:, creditor: "Nordea", **attributes).tap { |loan| loan.balances.create!(on: Date.iso8601(on), balance:) }
  end

  def prediction(**options) = BankTransactions::NetWorthPrediction.new(users: [ @user ], **options).call(at: @at)

  test "without debts the net worth grows by the average net of the last three months, between their worst and best" do
    moved("2026-08-15", 9_000, category: @salary)

    result = prediction

    assert_equal [ 10_000, 2_000, 1_000, 3_000, 0 ], result.to_h.values_at(:net_worth, :surplus, :low_surplus, :high_surplus, :interest)
    assert_equal Date.new(2026, 9, 1)..Date.new(2026, 11, 30), result.basis
    assert_equal [ "3 months", "6 months", "1 year", "2 years", "3 years", "5 years", "10 years" ], result.horizons.map(&:label)
    assert_equal [ Date.new(2027, 3, 10), 16_000, 13_000, 19_000 ], result.horizons.first.to_h.values_at(:date, :amount, :low, :high)
    assert_equal [ Date.new(2036, 12, 10), 250_000 ], result.horizons.last.to_h.values_at(:date, :amount)
    assert_equal 121, result.points.size

    assert_equal 2_500, prediction(basis_months: 6).surplus, "six months: 15 000 over six"
  end

  test "planned loans are paid their goal, and what a paid-off debt frees goes to the highest rate" do
    loan("Car loan", 1_000, interest_rate: 12, monthly_goal: 600)
    line = loan("Credit line", 2_000, interest_rate: 24)
    [ "2026-09-15", "2026-10-15", "2026-11-16" ].each { |on| moved(on, -100, loan: line) }
    loan("Loan from a friend", 500, balance_from_transactions: true, monthly_goal: 0)
    loan("Paid off", 0)

    result = prediction
    car, line, friend = result.debts

    assert_equal 6_500, result.net_worth
    assert_equal [ "Car loan", "Credit line", "Loan from a friend" ], result.debts.map(&:name)
    assert_equal [ 1_000, 12, :set, 600, true, Date.new(2027, 2, 1) ], car.to_h.values_at(:balance, :rate, :rate_source, :payment, :planned, :paid_off_on)
    # 100 a month of its own, the car loan's last 185.90 in February and its 600 from March on
    assert_equal [ 2_000, 24, :set, 100, false, Date.new(2027, 5, 1) ], line.to_h.values_at(:balance, :rate, :rate_source, :payment, :planned, :paid_off_on)
    assert_equal [ 0, :none, 0, true, nil ], friend.to_h.values_at(:rate, :rate_source, :payment, :planned, :paid_off_on)

    assert_equal 50, result.interest
    # interest: 50 + 42.90 + 33.86, then 20.54 + 6.95 and none after
    assert_equal BigDecimal("12373.24"), result.horizons.first.amount
    assert_equal BigDecimal("18345.75"), result.horizons.second.amount
    assert_equal BigDecimal("9373.24"), result.horizons.first.low
    assert_equal 6_500 + 120 * 2_000 - BigDecimal("154.25"), result.horizons.last.amount
  end

  test "a bank loan without a rate gets the one its recorded balances and payments imply; a card keeps how far it fell" do
    mortgage = loan("Mortgage", 10_000, on: "2026-09-01")
    mortgage.balances.create!(on: Date.new(2026, 12, 1), balance: 9_800)
    [ "2026-09-15", "2026-10-15", "2026-11-16" ].each { |on| moved(on, -150, loan: mortgage) }
    loan("Personal loan", 3_000)
    card = CreditCard.create!(bank_connection: @connection, uid: "card", name: "Credit Card", currency: "EUR", interest_rate: 18)
    card.balances.create!(on: Date.new(2026, 8, 31), booked: -3_000)
    card.balances.create!(on: Date.new(2026, 11, 30), booked: -2_400)

    mortgage, personal, card = prediction.debts

    # 450 paid for 200 off the balance: 250 of interest in 91 days on 9 900
    assert_equal [ BigDecimal("10.13"), :implied, 150, false ], mortgage.to_h.values_at(:rate, :rate_source, :payment, :planned)
    assert_equal [ 0, :none, 0 ], personal.to_h.values_at(:rate, :rate_source, :payment), "one recorded balance implies nothing"
    assert_equal [ "Credit Card", "Nordea", 2_400, 18, :set, 200 ], card.to_h.values_at(:name, :creditor, :balance, :rate, :rate_source, :payment)
  end

  test "a household leaves out a loan from one member to another" do
    other = users(:two)
    other.household_aliases.create!(name: "Alex Example")
    @user.loans.create!(name: "Loan from Alex", creditor: "Alex Example").balances.create!(on: Date.new(2026, 12, 1), balance: 1_000)

    assert_equal [ "Loan from Alex" ], prediction.debts.map(&:name)
    assert_empty BankTransactions::NetWorthPrediction.new(users: [ @user, other ]).call(at: @at).debts
  end
end
