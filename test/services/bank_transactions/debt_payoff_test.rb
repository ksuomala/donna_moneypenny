require "test_helper"

class BankTransactions::DebtPayoffTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @connection = @user.bank_connections.create!(session_id: "s", aspsp_name: "Nordea", aspsp_country: "FI", valid_until: 1.month.from_now)
    @account = @connection.bank_accounts.create!(uid: "checking", currency: "EUR")
    @at = Time.find_zone("Europe/Helsinki").local(2026, 12, 10, 12)
  end

  def moved(loan, on, amount)
    @account.bank_transactions.create!(entry_reference: SecureRandom.hex(4), status: "booked", occurred_on: Date.iso8601(on), amount:, currency: "EUR", loan:)
  end

  def payoff(users: [ @user ]) = BankTransactions::DebtPayoff.new(users:).call(at: @at)

  test "lists the loans being paid off and the cards with their pace and the month they reach zero" do
    friend = @user.loans.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true, paying_off: true)
    friend.balances.create!(on: Date.new(2026, 3, 31), balance: 0)
    moved(friend, "2026-08-20", 40_000)
    [ "2026-09-15", "2026-10-15", "2026-11-16" ].each { |on| moved(friend, on, -2_000) }
    @user.loans.create!(name: "Mortgage", creditor: "Nordea").balances.create!(on: Date.new(2026, 11, 1), balance: 250_000)
    card = CreditCard.create!(bank_connection: @connection, uid: "card", name: "Credit Card", currency: "EUR")
    card.balances.create!(on: Date.new(2026, 8, 31), booked: -3_000)
    card.balances.create!(on: Date.new(2026, 11, 30), booked: -2_400)

    result = payoff

    assert_equal [ "Loan from a friend", "Credit Card" ], result.debts.map(&:name)
    loan, card = result.debts
    assert_equal [ 34_000, 2_000, Date.new(2028, 4, 1) ], loan.to_h.values_at(:balance, :pace, :paid_off_on)
    assert_equal [ -2_000, -2_000, -2_000 ], loan.payments.map(&:amount)
    assert_equal Date.new(2026, 11, 16), loan.payments.first.occurred_on
    assert_equal [ Date.new(2026, 3, 31), Date.new(2026, 12, 10) ], loan.points.map(&:date).minmax
    assert_equal [ 40_000, 38_000, 36_000, 34_000, 34_000 ], loan.owed_points.map(&:amount)
    assert_equal [ "Nordea", 2_400, 200, Date.new(2027, 11, 1), [] ], card.to_h.values_at(:creditor, :balance, :pace, :paid_off_on, :payments)

    assert_equal 36_400, result.total
    assert_equal 2_200, result.pace
    assert_equal Date.new(2028, 4, 1), result.paid_off_on
    # The total starts where every debt's balance is known.
    assert_equal [ 43_000, 41_000, 39_000, 36_400, 36_400 ], result.points.map(&:amount)
  end

  test "this month's payment doesn't move the month the debt is paid off" do
    friend = @user.loans.create!(name: "Loan from a friend", creditor: "Friend", balance_from_transactions: true, paying_off: true)
    friend.balances.create!(on: Date.new(2026, 8, 31), balance: 10_000)
    [ "2026-09-15", "2026-10-15", "2026-11-16", "2026-12-08" ].each { |on| moved(friend, on, -1_000) }

    debt = payoff.debts.sole

    assert_equal 6_000, debt.balance
    assert_equal Date.new(2027, 6, 1), debt.paid_off_on
  end

  test "no debt-free month while a debt isn't shrinking; a paid-off loan doesn't hold it back" do
    growing = @user.loans.create!(name: "Credit line", creditor: "Nordea", balance_from_transactions: true, paying_off: true)
    growing.balances.create!(on: Date.new(2026, 8, 31), balance: 1_000)
    moved(growing, "2026-10-05", 300)
    done = @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus", paying_off: true)
    done.balances.create!(on: Date.new(2026, 11, 1), balance: 0)
    @user.loans.create!(name: "Personal loan", creditor: "Nordea", paying_off: true)
    CreditCard.create!(bank_connection: @connection, uid: "card", currency: "EUR").balances.create!(on: Date.new(2026, 11, 30), booked: 0)

    result = payoff

    assert_equal [ "Credit line", "Car loan", "Personal loan" ], result.debts.map(&:name)
    assert_equal [ 1_300, -100, nil ], result.debts.first.to_h.values_at(:balance, :pace, :paid_off_on)
    assert result.debts.second.paid_off?
    assert_nil result.debts.third.balance
    assert_nil result.paid_off_on

    growing.update!(paying_off: false)
    assert_nil payoff.paid_off_on, "a loan without a known balance has no month either"
  end

  test "a bank loan's pace is the fall between its recorded balances, not its payments" do
    loan = @user.loans.create!(name: "Credit line", creditor: "Nordea Rahoitus", paying_off: true)
    [ [ "2026-09-19", 9_000 ], [ "2026-10-20", 8_950 ], [ "2026-12-01", 8_760 ] ].each { |on, balance| loan.balances.create!(on:, balance:) }
    [ "2026-09-15", "2026-10-15", "2026-11-16" ].each { |on| moved(loan, on, -250) }

    debt = payoff.debts.sole

    # 240 less in 73 days, a fifth of a year
    assert_equal [ 8_760, 100, Date.new(2026, 9, 19)..Date.new(2026, 12, 1) ], debt.to_h.values_at(:balance, :pace, :pace_between)
    assert_equal Date.new(2034, 5, 1), debt.paid_off_on
    assert_equal 3, debt.payments.size

    loan.balances.create!(on: Date.new(2026, 6, 1), balance: 9_500)
    loan.balances.create!(on: Date.new(2026, 9, 1), balance: 9_125)
    assert_equal Date.new(2026, 9, 1)..Date.new(2026, 12, 1), payoff.debts.sole.pace_between, "from the last balance three months before the latest"
  end

  test "a bank loan has no pace until its recorded balances are a month apart" do
    loan = @user.loans.create!(name: "Credit line", creditor: "Nordea Rahoitus", paying_off: true)
    loan.balances.create!(on: Date.new(2026, 11, 20), balance: 9_000)
    moved(loan, "2026-11-16", -250)
    assert_nil payoff.debts.sole.pace

    loan.balances.create!(on: Date.new(2026, 12, 5), balance: 8_900)
    assert_equal [ nil, nil, nil ], payoff.debts.sole.to_h.values_at(:pace, :pace_between, :paid_off_on)
  end

  test "a household leaves out a loan from one member to another" do
    other = users(:two)
    other.household_aliases.create!(name: "Alex Example")
    @user.loans.create!(name: "Loan from Alex", creditor: "Alex Example", paying_off: true)
    @user.loans.create!(name: "Car loan", creditor: "Nordea Rahoitus", paying_off: true)

    assert_equal [ "Car loan", "Loan from Alex" ], payoff.debts.map(&:name).sort
    assert_equal [ "Car loan" ], payoff(users: [ @user, other ]).debts.map(&:name)
  end
end
