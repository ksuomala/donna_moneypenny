module BankTransactions
  # A user's totals per category for a date range, split into incomes and expenses. With
  # several users (a household) the totals are combined: categories with the same name and
  # kind merge into one slice, and money that moved between the members (any transaction
  # whose counterparty is another member, by the names in HouseholdAlias, e.g. rent paid to
  # each other) is left out whatever its category on either side.
  #
  # Expense and income categories show their totals as positive amounts (refunds reduce an
  # expense). Each investment sub-category is netted into one figure: rent 1000 minus vastike 280
  # is an income of 720, and an investment that cost more than it brought in shows as an expense. Uncategorized transactions count as "Uncategorized", money out as an
  # expense and money in as an income. Pending transactions are left out (every sync replaces
  # them), and so are categories excluded from stats.
  #
  # Cash: withdrawals go in an excluded category named Cash, and cash spending is logged on a
  # manual account in its real category. Whatever was withdrawn in the range, not logged and not
  # still in the wallet (by the counted balances) shows as "Uncategorized cash withdrawals".
  class Stats
    UNCATEGORIZED = "Uncategorized".freeze
    CASH = "Cash".freeze
    UNCATEGORIZED_CASH = "Uncategorized cash withdrawals".freeze

    # kind is the category's kind (expense, income or investment), or uncategorized.
    Slice = Data.define(:name, :amount, :kind) do
      def investment? = kind == "investment"
      def uncategorized? = kind == "uncategorized"
    end

    # balance is what's owed at the end of the range and change how much that moved during it
    # (nil when we don't know the balance at either end, see Loan#balance_current_on?). taken
    # is the money received from the loan in the range and paid the payments made on it, both
    # as positive amounts. limit is a credit card's credit limit; loans have none.
    # interest_rate is a loan's yearly rate in percent and interest_estimate what that makes
    # over the range (Stats#interest_estimate), both nil for a card and while the rate isn't known.
    LoanRow = Data.define(:name, :creditor, :balance, :change, :taken, :paid, :limit, :interest_rate, :interest_estimate) do
      def initialize(limit: nil, interest_rate: nil, interest_estimate: nil, **attributes) = super
    end

    # balance is the account's balance at the end of the range and change how much it moved
    # during it (nil when we don't know).
    AccountRow = Data.define(:name, :balance, :change)

    # received and costs are the money in and out of an investment in the range, and loan_paid
    # its share of the payments on the loan taken for it (loan is that loan's name); all
    # positive amounts.
    InvestmentRow = Data.define(:name, :received, :costs, :loan, :loan_paid) do
      def net = received - costs
      def after_loan = net - loan_paid
    end

    attr_reader :range, :users

    def initialize(range, user: nil, users: nil)
      @range = range
      @users = Array(users.presence || user)
      raise ArgumentError, "Stats need at least one user" if @users.empty?
    end

    def user = users.first
    def household? = users.many?

    # Slices are signed, so money in is income and money out an expense whatever the kind.
    def incomes
      slices.select { |slice| slice.amount.positive? }.sort_by { |slice| -slice.amount }
    end

    def expenses
      slices.select { |slice| slice.amount.negative? }.map { |slice| slice.with(amount: -slice.amount) }.sort_by { |slice| -slice.amount }
    end

    def income_total = incomes.sum(BigDecimal(0), &:amount)
    def expense_total = expenses.sum(BigDecimal(0), &:amount)
    def net = income_total - expense_total

    # Loans are excluded from income and expenses, so they get their own summary, which the
    # credit cards join. Paid-off loans with no money moving in the range are left out.
    def loans
      @loans ||= loan_rows + credit_card_rows
    end

    def loan_total = loans.filter_map(&:balance).sum(BigDecimal(0))
    def loans_taken = loans.sum(BigDecimal(0), &:taken)
    def loans_paid = loans.sum(BigDecimal(0), &:paid)

    # What is left of the net after the loan payments. Money borrowed is not income, so it
    # doesn't count: this is what the period would have looked like without new loans.
    def cashflow = net - loans_paid

    # The money that moved on the loans: taken minus paid, so payments come out negative. A
    # payment counts in full, interest and fees included.
    def debt_payments = loans_taken - loans_paid

    # How much less is owed at the end of the range than before it (negative when the debt
    # grew), over the loans and cards whose change is known; nil when none is.
    def debt_reduced
      changes = loans.filter_map(&:change)
      -changes.sum(BigDecimal(0)) if changes.any?
    end

    def debt_reduced_unknown = loans.count { |row| row.change.nil? }

    # The part of the loan payments that didn't bring the balance down, over the loans whose
    # change is known; nil when none is.
    def loan_interest
      known = loan_rows.select(&:change)
      known.sum(BigDecimal(0)) { |row| row.paid - row.taken + row.change } if known.any?
    end

    def loan_interest_unknown = loan_rows.count { |row| row.change.nil? }

    # The interest by the loans' yearly rates, over the loans that have one; nil when none has.
    def loan_interest_estimate
      estimates = loan_rows.filter_map(&:interest_estimate)
      estimates.sum(BigDecimal(0)) if estimates.any?
    end

    def loan_interest_estimate_unknown = loan_rows.count { |row| row.interest_estimate.nil? }

    # Each investment with money moving in the range, or with payments on the loan taken for it
    # (TransactionCategory#financing_loan). A loan taken for several investments has its
    # payments split evenly between them. Members' investments with the same name are one row.
    def investments
      @investments ||= begin
        categories = TransactionCategory.in_stats.investment.where(user: users).includes(:financing_loan)
        moved = scope.where(transaction_category_id: categories.map(&:id))
        received = moved.where(amount: 0.01..).group(:transaction_category_id).sum(:amount)
        costs = moved.where(amount: ...0).group(:transaction_category_id).sum(:amount)

        rows = categories.group_by(&:name).map do |name, same_name|
          InvestmentRow.new(name:,
                            received: same_name.sum(BigDecimal(0)) { |category| received.fetch(category.id, 0) },
                            costs: -same_name.sum(BigDecimal(0)) { |category| costs.fetch(category.id, 0) },
                            loan: same_name.filter_map(&:financing_loan).map(&:name).uniq.to_sentence.presence,
                            loan_paid: same_name.sum(BigDecimal(0)) { |category| financing_loan_paid(category) })
        end
        rows.reject { |row| row.received.zero? && row.costs.zero? && row.loan_paid.zero? }.sort_by(&:name)
      end
    end

    def investment_total
      InvestmentRow.new(name: "Total", loan: nil, received: investments.sum(BigDecimal(0), &:received),
                        costs: investments.sum(BigDecimal(0), &:costs), loan_paid: investments.sum(BigDecimal(0), &:loan_paid))
    end

    # Current and savings accounts with the balance the bank last reported on or before the
    # end of the range.
    def accounts
      @accounts ||= BankAccount.owned_by(users).deposit.order(:id).map do |account|
        balance = account.balance_on(range.end)
        before = account.balance_on(range.begin - 1)
        AccountRow.new(name: account.display_name, balance:, change: (balance - before if balance && before))
      end
    end

    def account_total = accounts.filter_map(&:balance).sum(BigDecimal(0))
    def account_change_total = accounts.filter_map(&:change).reduce(:+)

    # The transactions behind a slice of the incomes (side :income) or the expenses (:expense),
    # largest first on that side; refunds and an investment's other side come last.
    def transactions(slice, side)
      rows =
        if slice.name == UNCATEGORIZED_CASH
          cash_withdrawals.or(cash_logged)
        elsif slice.uncategorized?
          scope.where(transaction_category_id: nil).where(amount: side == :income ? 0.01.. : ...0)
        else
          scope.joins(:transaction_category).merge(TransactionCategory.in_stats.where(name: slice.name, kind: slice.kind))
        end
      rows.includes(:bank_account).order(amount: side == :income ? :desc : :asc, occurred_on: :asc)
    end

    # What moved between the members in the range and is left out: money out as a positive amount.
    def internal_transfers
      @internal_transfers ||= household? ? -all.where(id: internal_transfer_ids).where(amount: ...0).sum(:amount) : BigDecimal(0)
    end

    private

    def all
      BankTransaction.booked.where(occurred_on: range).where(bank_account_id: BankAccount.owned_by(users).select(:id))
    end

    def scope
      household? ? all.where.not(id: internal_transfer_ids) : all
    end

    # Transactions with another member of the household on the other side, by that member's
    # aliases in the counterparty or the description (a MobilePay payment names the payment
    # service as the counterparty and the person in the description): payments between
    # members, whichever side and whatever the category.
    def internal_transfer_ids
      @internal_transfer_ids ||= users.flat_map do |member|
        others = HouseholdAlias.where(user: users - [ member ]).pluck(:name)
        next [] if others.empty?

        all.where(bank_account_id: member.bank_accounts.select(:id)).pluck(:id, :counterparty_name, :description)
          .filter_map { |id, counterparty, description| id if HouseholdAlias.match?(counterparty, others) || HouseholdAlias.match?(description, others) }
      end
    end

    def slices
      @slices ||= category_slices + uncategorized_slices + uncategorized_cash_slices
    end

    # Net sum per category, keeping only the sides that make sense for its kind: an expense
    # category that comes out positive (more refunds than spending) is dropped, likewise an
    # income category that comes out negative.
    def category_slices
      sums = scope.joins(:transaction_category).merge(TransactionCategory.in_stats)
        .group(:transaction_category_id).sum(:amount)
      categories = TransactionCategory.where(id: sums.keys).index_by(&:id)

      # Members' categories with the same name and kind are one slice.
      merged = sums.each_with_object(Hash.new(BigDecimal(0))) do |(category_id, amount), totals|
        category = categories[category_id]
        totals[[ category.name, category.kind ]] += amount
      end

      merged.filter_map do |(name, kind), amount|
        next if amount.zero?
        next if kind == "expense" && amount.positive?
        next if kind == "income" && amount.negative?

        Slice.new(name:, amount:, kind:)
      end
    end

    # Not netted: money in and money out are unrelated until they're categorized.
    def uncategorized_slices
      uncategorized = scope.where(transaction_category_id: nil)
      [ uncategorized.where(amount: ...0), uncategorized.where(amount: 0.01..) ].filter_map do |side|
        amount = side.sum(:amount)
        Slice.new(name: UNCATEGORIZED, amount:, kind: "uncategorized") unless amount.zero?
      end
    end

    # Withdrawn (money out in an excluded Cash category, net of cash paid back in), plus the net of
    # what was logged on manual accounts, minus how much the counted wallet balance grew. A wallet
    # counted only on one side of the range counts as unchanged. Below zero shows nothing.
    def uncategorized_cash_slices
      withdrawn = -cash_withdrawals.sum(:amount)
      logged = cash_logged.sum(:amount)
      kept = wallets.sum(BigDecimal(0)) do |wallet|
        before = wallet.balance_on(range.begin - 1)
        after = wallet.balance_on(range.end)
        before && after ? after - before : 0
      end
      unaccounted = withdrawn + logged - kept
      unaccounted.positive? ? [ Slice.new(name: UNCATEGORIZED_CASH, amount: -unaccounted, kind: "uncategorized") ] : []
    end

    def wallets = @wallets ||= ManualAccount.owned_by(users).to_a
    def cash_category_ids = @cash_category_ids ||= TransactionCategory.where(user: users, name: CASH, exclude_from_stats: true).ids

    def cash_withdrawals
      scope.where(transaction_category_id: cash_category_ids).where.not(bank_account_id: wallets.map(&:id))
    end

    def cash_logged
      on_wallets = scope.where(bank_account_id: wallets.map(&:id))
      on_wallets.where(transaction_category_id: nil).or(on_wallets.where.not(transaction_category_id: cash_category_ids))
    end

    # In a household, a loan from one member to another (the creditor is another member, by
    # their aliases) is money inside the household and is left out.
    def loan_rows
      @loan_rows ||= Loan.where(user: users).order(:name).filter_map do |loan|
        next if household? && HouseholdAlias.match?(loan.creditor, HouseholdAlias.where(user: users - [ loan.user ]).pluck(:name))

        balance = loan.balance_on(range.end)
        before = loan.balance_on(range.begin - 1)
        moved = loan.bank_transactions.booked.where(occurred_on: range)
        taken = moved.where(amount: 0.01..).sum(:amount)
        paid = -moved.where(amount: ...0).sum(:amount)
        next if balance&.zero? && taken.zero? && paid.zero?

        known = loan.balance_current_on?(range.end) && loan.balance_current_on?(range.begin - 1)
        LoanRow.new(name: loan.name, creditor: loan.creditor, balance:, change: (balance - before if known), taken:, paid:,
                    interest_rate: loan.interest_rate, interest_estimate: interest_estimate(loan.interest_rate, [ before, balance ].compact))
      end
    end

    # A yearly rate on the mean of what was owed before the range and at its end (either one
    # when the other isn't known), for the days of the range up to today.
    def interest_estimate(rate, balances)
      return if rate.nil? || balances.empty?

      days = ([ range.end, Time.find_zone(NetWorth::TIME_ZONE).today ].min - range.begin).to_i + 1
      (balances.sum / balances.size * rate / 100 * [ days, 0 ].max / 365).round(2)
    end

    def financing_loan_paid(category)
      loan = category.financing_loan
      return BigDecimal(0) unless loan

      -loan.bank_transactions.booked.where(occurred_on: range, amount: ...0).sum(:amount) / loan.financed_categories.size
    end

    # A credit card is listed with what's owed on it and how that changed over the range. Its
    # purchases are already in the expenses and payments onto it are Own, so it has no taken
    # and paid. A card with nothing owed and nothing moving in the range is left out.
    def credit_card_rows
      BankAccount.owned_by(users).where(type: CreditCard.sti_name).order(:id).filter_map do |card|
        balance = card.owed_on(range.end)
        before = card.owed_on(range.begin - 1)
        next if balance&.zero? && card.bank_transactions.booked.where(occurred_on: range).none?

        LoanRow.new(name: card.display_name, creditor: card.creditor, balance:, change: (balance - before if balance && before),
                    taken: 0, paid: 0, limit: card.credit_limit)
      end
    end
  end
end
