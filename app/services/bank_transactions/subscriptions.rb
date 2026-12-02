module BankTransactions
  # Finds a user's monthly payments in their history and creates a Subscription for each
  # (subscriptions:detect): booked money out to one counterparty, at least MIN_PAYMENTS in a row
  # about a month apart (MONTHLY_GAP days), within the last year. A run that has stopped counts
  # too, so a payment that quietly ended shows as missing; the user switches off the ones they
  # cancelled. Payments to one counterparty with a reference of their own that repeats (two
  # apartments' fees to the same housing company) are subscriptions of their own.
  #
  # Left out: categories excluded from stats (loan installments, own transfers) and anything
  # one of the user's subscriptions, on or off, already covers.
  class Subscriptions
    MIN_PAYMENTS = 3
    MONTHLY_GAP = 20..40
    LOOKBACK = 12.months

    # Returns the new subscriptions; dry_run builds them without saving.
    def self.detect!(user = Categorization.acting, dry_run: false, today: Date.current)
      existing = user.subscriptions.to_a
      payments = user.bank_transactions.booked.where(amount: ...0, occurred_on: (today - LOOKBACK)..)
        .where.not(counterparty_name: [ nil, "" ]).includes(:transaction_category)
        .reject { |transaction| transaction.transaction_category&.exclude_from_stats? }

      groups(payments).filter_map do |reference, group|
        run = monthly_run(group) or next
        latest = run.last
        next if existing.any? { |subscription| subscription.matches?(latest) }

        name = [ latest.counterparty_name.squish, ("…#{reference.last(4)}" if reference) ].compact.join(" ")
        subscription = Subscription.new(user:, name:, counterparty: latest.counterparty_name, reference:, amount: median(run.map { |t| -t.amount }))
        next unless subscription.valid?

        subscription.save! unless dry_run
        subscription
      end
    end

    # [reference, payments] per counterparty, and per reference under it when that reference repeats.
    def self.groups(payments)
      payments.group_by { |transaction| transaction.counterparty_name.squish.downcase }.values.flat_map do |to_one|
        by_reference = to_one.group_by { |transaction| CategorizationRule.normalize_reference(transaction.reference_number) }
        repeating = by_reference.select { |reference, with| reference && with.size >= MIN_PAYMENTS }
        repeating.to_a << [ nil, to_one - repeating.values.flatten ]
      end
    end

    # The latest stretch of payments a month apart, or nil when there is none long enough.
    def self.monthly_run(payments)
      payments.sort_by(&:occurred_on)
        .slice_when { |earlier, later| !MONTHLY_GAP.cover?((later.occurred_on - earlier.occurred_on).to_i) }
        .select { |run| run.size >= MIN_PAYMENTS }.last
    end

    def self.median(amounts) = amounts.sort[amounts.size / 2]
  end
end
