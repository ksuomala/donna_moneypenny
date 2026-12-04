module BankTransactions
  # Where the net worth is heading: a run from today, month by month, ten years on.
  #
  # Each month the net worth moves by the surplus minus the interest on the debts. The surplus
  # is the average net (income − expenses, as on the stats page) of the last full months
  # (basis_months, three by default); the worst and the best of those months give the low and
  # the high end. A loan payment doesn't move the net worth itself: it takes the same off the
  # account and off the debt, except for the interest. Assets keep today's value.
  #
  # The debts are the loans with something owed and the credit cards. A loan with a monthly goal
  # (loans:monthly_goal) is paid that much a month until it is gone, and not at all with a goal
  # of 0. The others keep what was paid on them a month over the same months (for a card, how
  # far what's owed fell), and the money freed when any debt is paid off goes to the one of them
  # with the highest interest rate, then the next. Once they are gone it stays on the account.
  #
  # A debt grows by a twelfth of its yearly rate each month before it is paid. The rate is the
  # one set (loans:interest_rate, accounts:interest_rate), else for a bank loan the one its
  # recorded balances and payments imply (implied_rate), else none.
  class NetWorthPrediction
    MONTHS = 120
    HORIZONS = { 3 => "3 months", 6 => "6 months", 12 => "1 year", 24 => "2 years", 36 => "3 years", 60 => "5 years", 120 => "10 years" }.freeze
    BASES = [ 3, 6, 12 ].freeze
    IMPLIED_RATE_MONTHS = 3
    # An implied rate past this is new borrowing or a mistyped balance, not interest.
    MAX_IMPLIED_RATE = 40

    Point = Data.define(:date, :amount, :low, :high)
    Horizon = Data.define(:label, :date, :amount, :low, :high)

    # balance is what's owed today and payment what goes on the debt a month to begin with.
    # rate is percent a year and rate_source where it is from: :set, :implied or :none.
    # planned says the payment is the loan's monthly goal. paid_off_on is the month the debt
    # reaches zero, nil when it doesn't within the run.
    Debt = Data.define(:name, :creditor, :balance, :rate, :rate_source, :payment, :planned, :paid_off_on)

    # basis is the full months the surplus is from; interest the first month's interest.
    Result = Data.define(:net_worth, :basis, :surplus, :low_surplus, :high_surplus, :interest, :points, :horizons, :debts)

    Running = Struct.new(:name, :creditor, :owed, :rate, :rate_source, :payment, :planned, :balance, :paid_off_month)

    def initialize(users:, basis_months: BASES.first)
      @users = Array(users)
      raise ArgumentError, "A prediction needs at least one user" if @users.empty?

      @basis_months = basis_months
    end

    def call(at: Time.current)
      @today = at.in_time_zone(NetWorth::TIME_ZONE).to_date
      @month = @today.beginning_of_month
      @basis = @month.months_ago(@basis_months)..(@month - 1)

      nets = (1..@basis_months).map { |ago| Stats.new(@month.months_ago(ago).all_month, users: @users).net }
      surplus = (nets.sum / nets.size).round(2)
      net_worth = NetWorth.new(users: @users).call(at:).amount
      debts = loan_debts + card_debts
      interests = run(debts)

      paid = BigDecimal(0)
      points = [ Point.new(date: @today, amount: net_worth, low: net_worth, high: net_worth) ]
      interests.each.with_index(1) do |interest, month|
        paid += interest
        points << Point.new(date: @today.months_since(month), amount: net_worth + month * surplus - paid,
                            low: net_worth + month * nets.min - paid, high: net_worth + month * nets.max - paid)
      end

      Result.new(net_worth:, basis: @basis, surplus:, low_surplus: nets.min, high_surplus: nets.max, interest: interests.first, points:,
                 horizons: HORIZONS.map { |month, label| Horizon.new(label:, **points[month].to_h) },
                 debts: debts.map { |debt| result(debt) })
    end

    private

    # Pays the debts month by month; returns each month's interest.
    def run(debts)
      freed = BigDecimal(0)

      (1..MONTHS).map do |month|
        interest = debts.sum(BigDecimal(0)) { |debt| accrue(debt) }
        spare = freed
        debts.each do |debt|
          next unless debt.balance.positive? && debt.payment.positive?

          spare += debt.payment - pay(debt, debt.payment, month)
          freed += debt.payment if debt.balance.zero?
        end
        debts.reject(&:planned).sort_by { |debt| [ -debt.rate, debt.name ] }.each do |debt|
          next unless debt.balance.positive? && spare.positive?

          spare -= pay(debt, spare, month)
          freed += debt.payment if debt.balance.zero?
        end
        interest
      end
    end

    def accrue(debt)
      return BigDecimal(0) unless debt.balance.positive?

      (debt.balance * debt.rate / 1200).round(2).tap { |interest| debt.balance += interest }
    end

    def pay(debt, amount, month)
      [ amount, debt.balance ].min.tap do |paid|
        debt.balance -= paid
        debt.paid_off_month = month if debt.balance.zero?
      end
    end

    def result(debt)
      Debt.new(name: debt.name, creditor: debt.creditor, balance: debt.owed, rate: debt.rate, rate_source: debt.rate_source,
               payment: debt.payment, planned: debt.planned, paid_off_on: debt.paid_off_month && @month.months_since(debt.paid_off_month))
    end

    # A loan from one household member to another is money inside the household (see Stats).
    def loan_debts
      aliases = HouseholdAlias.where(user: @users).pluck(:user_id, :name).group_by(&:first).transform_values { |rows| rows.map(&:last) }

      Loan.where(user: @users).order(:name).filter_map do |loan|
        next if @users.many? && HouseholdAlias.match?(loan.creditor, aliases.except(loan.user_id).values.flatten)

        owed = loan.balance_on(@today)
        next unless owed&.positive?

        rate, rate_source = loan_rate(loan)
        paid = -loan.bank_transactions.booked.where(occurred_on: @basis, amount: ...0).sum(:amount) / @basis_months
        Running.new(name: loan.name, creditor: loan.creditor, owed:, rate:, rate_source:, payment: (loan.monthly_goal || paid).round(2),
                    planned: !loan.monthly_goal.nil?, balance: owed)
      end
    end

    def card_debts
      BankAccount.owned_by(@users).where(type: CreditCard.sti_name).order(:id).filter_map do |card|
        owed = card.owed_on(@today)
        next unless owed&.positive?

        before = card.owed_on(@basis.begin - 1)
        after = card.owed_on(@basis.end)
        fell = before && after ? [ (before - after) / @basis_months, 0 ].max : 0
        Running.new(name: card.display_name, creditor: card.creditor, owed:, rate: card.interest_rate || 0,
                    rate_source: card.interest_rate ? :set : :none, payment: fell.round(2), planned: false, balance: owed)
      end
    end

    def loan_rate(loan)
      return [ loan.interest_rate, :set ] if loan.interest_rate
      return [ BigDecimal(0), :none ] if loan.balance_from_transactions?

      implied = implied_rate(loan)
      implied ? [ implied, :implied ] : [ BigDecimal(0), :none ]
    end

    # The yearly rate a bank loan's history implies: what was paid on it between two recorded
    # balances beyond how far the balance fell, against the mean of the two. From the last
    # balance at least three months before the latest (the first one, in a shorter history);
    # nil until the two are a month apart, or when it comes out negative or past MAX_IMPLIED_RATE.
    def implied_rate(loan)
      recorded = loan.balances.where(on: ..@today).order(:on)
      latest = recorded.last
      return unless latest

      from = recorded.where(on: ..latest.on.months_ago(IMPLIED_RATE_MONTHS)).last || recorded.first
      return if from.on > latest.on.prev_month

      moved = loan.bank_transactions.booked.where(occurred_on: (from.on + 1)..latest.on).sum(:amount)
      interest = latest.balance - from.balance - moved
      mean = (from.balance + latest.balance) / 2
      return unless mean.positive?

      rate = (interest * 365 * 100 / (mean * (latest.on - from.on).to_i)).round(2)
      rate if rate.between?(0, MAX_IMPLIED_RATE)
    end
  end
end
