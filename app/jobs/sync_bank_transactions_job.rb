# Daily import of new bank transactions (scheduled in config/recurring.yml).
# Enable Banking has no webhooks for account data, so this polls. Banks typically allow
# about 4 unattended fetches per account per day, so don't schedule it more often than that.
class SyncBankTransactionsJob < ApplicationJob
  queue_as :default

  # With account_id only that account is fetched (bin/rails bank:sync ACCOUNT=5), to redo one
  # account without spending the others' daily fetches.
  def perform(account_id: nil)
    failures = []

    BankConnection.active.includes(:bank_accounts).find_each do |connection|
      unless connection.valid_until.future?
        connection.expired!
        Rails.logger.warn("[bank sync] #{connection.aspsp_name} consent expired on #{connection.valid_until}; reconnect needed")
        next
      end

      connection.bank_accounts.each do |account|
        next if account_id && account.id != account_id

        new_count = BankTransactions::Sync.new(account).call
        Rails.logger.info("[bank sync] #{account.display_name}: #{new_count} new booked transaction(s)")
      rescue StandardError => e
        failures << "#{account.display_name}: #{e.message}"
        Rails.logger.error("[bank sync] #{account.display_name} failed: #{e.message}")
      end
    end

    # Fail the job (visible in Solid Queue's failed executions) after trying every account.
    raise EnableBanking::Client::Error, "Bank sync failed for #{failures.size} account(s): #{failures.join('; ')}" if failures.any?
  ensure
    # Rules first, then the categorizer, for every user with categories, also when an account
    # failed: the others' transactions are new.
    User.categorizing.each { |user| apply_rules(user) } if Rails.configuration.x.categorizer.rules
    CategorizeTransactionsJob.perform_later
    # A receipt sent in before its payment was booked finds it now.
    Receipt.match_transactions!
  end

  private

  # One user's rules on their transactions. A broken rule must not stop the categorizer, so its
  # errors are only logged.
  def apply_rules(user)
    result = BankTransactions::Rules.refresh!(user)
    Rails.logger.info("[rules] #{user.email_address}: #{result[:retired].size} retired, #{result[:derived].size} derived, " \
                      "#{result[:applied].categorized.values.sum} transaction(s) categorized, #{result[:applied].linked} linked to a loan")
  rescue StandardError => e
    Rails.logger.error("[rules] #{user.email_address} failed: #{e.class}: #{e.message}")
  end
end
