module BankTransactions
  # The debts being cleared and how that is going: the loans marked paying_off
  # (loans:paying_off) and every credit card with something owed. As of today, whatever period
  # the stats page shows.
  #
  # A debt's pace is how much it shrank per month. For a card it is the fall in what's owed
  # over the last three full months, and for an interest-free loan (balance_from_transactions)
  # the payments made minus the money taken over them. A bank loan's payments are part
  # interest, so its pace is the fall between its recorded balances (recorded_pace).
  # paid_off_on is the month the debt reaches zero at that pace, nil when it isn't shrinking
  # or the pace isn't known.
  class DebtPayoff
    PACE_MONTHS = 3
    HISTORY_MONTHS = 12

    Point = Data.define(:date, :amount)

    # points are the month-end balances we know of, oldest first, ending today; payments the
    # loan's transactions in the last three full months, newest first (none for a card).
    # pace_between is the days of the two recorded balances a bank loan's pace was counted
    # between, nil when the pace is over the last three full months.
    Debt = Data.define(:name, :creditor, :balance, :pace, :pace_between, :paid_off_on, :points, :payments) do
      def paid_off? = balance&.zero?

      # From when there was something owed: a chart shouldn't start at the zero before the loan was taken.
      def owed_points = points.drop_while { |point| point.amount.zero? }
    end

    # points are the totals on the days every debt's balance is known.
    Result = Data.define(:debts, :points) do
      def total = debts.filter_map(&:balance).sum(BigDecimal(0))
      def pace = debts.filter_map(&:pace).sum(BigDecimal(0))

      # Each debt at its own pace: debt-free when the last one is, unknown while one isn't shrinking.
      def paid_off_on
        open = debts.reject(&:paid_off?)
        open.map(&:paid_off_on).max if open.any? && open.all?(&:paid_off_on)
      end
    end

    def initialize(users:)
      @users = Array(users)
      raise ArgumentError, "Debt payoff needs at least one user" if @users.empty?
    end

    def call(at: Time.current)
      @today = at.in_time_zone(NetWorth::TIME_ZONE).to_date
      @month = @today.beginning_of_month
      @window = @month.months_ago(PACE_MONTHS)..(@month - 1)
      @dates = HISTORY_MONTHS.downto(1).map { |ago| @month.months_ago(ago - 1) - 1 } + [ @today ]

      debts = (loan_debts + card_debts).sort_by { |debt| [ -(debt.balance || 0), debt.name ] }
      points = @dates.filter_map do |date|
        amounts = debts.map { |debt| debt.points.find { |point| point.date == date }&.amount }
        Point.new(date:, amount: amounts.sum) if amounts.any? && amounts.all?
      end

      Result.new(debts:, points:)
    end

    private

    # A loan from one household member to another is money inside the household (see Stats).
    def loan_debts
      loans = Loan.where(user: @users, paying_off: true).reject do |loan|
        @users.many? && HouseholdAlias.match?(loan.creditor, HouseholdAlias.where(user: @users - [ loan.user ]).pluck(:name))
      end

      loans.map do |loan|
        moved = loan.bank_transactions.booked.where(occurred_on: @window)
        pace, pace_between = loan.balance_from_transactions? ? -moved.sum(:amount) / PACE_MONTHS : recorded_pace(loan)
        debt(name: loan.name, creditor: loan.creditor, pace:, pace_between:,
             payments: moved.includes(:bank_account).order(occurred_on: :desc, id: :desc).to_a) { |date| loan.balance_on(date) }
      end
    end

    # The fall per month between two recorded balances, with their days: from the last one at
    # least three months before the latest (the first one, in a shorter history) to the latest.
    # Nil until the two are a month apart.
    def recorded_pace(loan)
      recorded = loan.balances.where(on: ..@today).order(:on)
      latest = recorded.last
      return unless latest

      from = recorded.where(on: ..latest.on.months_ago(PACE_MONTHS)).last || recorded.first
      return if from.on > latest.on.prev_month

      [ ((from.balance - latest.balance) * 365 / (12 * (latest.on - from.on).to_i)).round(2), from.on..latest.on ]
    end

    def card_debts
      BankAccount.owned_by(@users).where(type: CreditCard.sti_name).order(:id).filter_map do |card|
        before = card.owed_on(@window.begin - 1)
        after = card.owed_on(@window.end)
        row = debt(name: card.display_name, creditor: card.creditor, pace: ((before - after) / PACE_MONTHS if before && after),
                   payments: []) { |date| card.owed_on(date) }
        row if row.balance&.positive?
      end
    end

    # The month of the last payment, when each month from this one on brings the debt down by the pace.
    def debt(name:, creditor:, pace:, payments:, pace_between: nil, &balance_on)
      balance = balance_on.call(@today)
      owed = balance_on.call(@month - 1) || balance
      paid_off_on = @month.months_since((owed / pace).ceil - 1) if balance&.positive? && owed.positive? && pace&.positive?
      points = @dates.filter_map { |date| balance_on.call(date)&.then { |amount| Point.new(date:, amount:) } }

      Debt.new(name:, creditor:, balance:, pace:, pace_between:, paid_off_on:, points:, payments:)
    end
  end
end
