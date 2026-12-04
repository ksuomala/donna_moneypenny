namespace :transactions do
  # The tasks below work on the acting user's transactions (EMAIL=..., default the owner;
  # lib/tasks/acting_user.rake).

  desc "Print categories, accounts and known counterparty categories (read-only). EMAIL=... for another user"
  task categorization_context: :environment do
    puts BankTransactions::Categorization.context(user: acting_user)
  end

  desc "Print the oldest uncategorized booked transactions (read-only). LIMIT=200 EMAIL=..."
  task uncategorized: :environment do
    puts BankTransactions::Categorization.uncategorized(limit: Integer(ENV.fetch("LIMIT", "200")), user: acting_user)
  end

  desc "Fill in missing categories. ASSIGN=\"transaction_id=category_id,...\" DRY_RUN=1 to preview. EMAIL=... for another user"
  task categorize: :environment do
    dry_run = ENV["DRY_RUN"].present?
    result = BankTransactions::Categorization.apply(BankTransactions::Categorization.parse(ENV.fetch("ASSIGN")), dry_run: dry_run, user: acting_user)
    names = TransactionCategory.where(id: result.applied.values).pluck(:id, :name).to_h

    puts "#{dry_run ? "Would categorize" : "Categorized"} #{result.applied.size} transactions"
    result.applied.values.tally.sort_by { |_, count| -count }.each { |id, count| puts "  #{count}\t#{names[id]}" }
    puts "Skipped (already categorized, pending or missing): #{result.skipped.join(", ")}" if result.skipped.any?
  end

  desc "Add a transaction to a manual account (cash), in euros, money out negative. " \
       "ACCOUNT=id ON=2026-11-05 AMOUNT=-12.50 COUNTERPARTY=... DESCRIPTION=... CATEGORY=id DRY_RUN=1 to preview. EMAIL=... for another user"
  task create: :environment do
    account = ManualAccount.where(user: acting_user).find(ENV.fetch("ACCOUNT"))
    category = TransactionCategory.where(user: acting_user).find(ENV["CATEGORY"]) if ENV["CATEGORY"].present?
    dry_run = ENV["DRY_RUN"].present?
    transaction = account.record!(on: Date.iso8601(ENV.fetch("ON")), amount: BigDecimal(ENV.fetch("AMOUNT")),
                                  counterparty: ENV["COUNTERPARTY"], description: ENV["DESCRIPTION"], category: category, dry_run: dry_run)

    puts "#{dry_run ? "Would add" : "Added #{transaction.id}:"} #{transaction.occurred_on} #{transaction.amount.to_s("F")} EUR on #{account.display_name}, " \
         "#{[ transaction.counterparty_name, transaction.description ].compact.join(" / ").presence || "no counterparty"}, #{category&.name || "uncategorized"}"
  end

  desc "Move transactions to another category, also ones already categorized (the user's explicit decision; a loan link is dropped). " \
       "ASSIGN=\"transaction_id=category_id,...\" DRY_RUN=1 to preview. EMAIL=... for another user"
  task recategorize: :environment do
    dry_run = ENV["DRY_RUN"].present?
    result = BankTransactions::Categorization.reassign(BankTransactions::Categorization.parse(ENV.fetch("ASSIGN")), dry_run: dry_run, user: acting_user)
    names = TransactionCategory.where(id: result.applied.values).pluck(:id, :name).to_h

    puts "#{dry_run ? "Would move" : "Moved"} #{result.applied.size} transactions"
    result.applied.values.tally.sort_by { |_, count| -count }.each { |id, count| puts "  #{count}\t#{names[id]}" }
    puts "Skipped (already there, pending or missing): #{result.skipped.join(", ")}" if result.skipped.any?
  end

  desc "Take the category, rule and loan off every transaction of a user, to start over. EMAIL=... DRY_RUN=1 to preview"
  task clear_categories: :environment do
    user = User.find_by!(email_address: ENV.fetch("EMAIL").strip.downcase)
    dry_run = ENV["DRY_RUN"].present?
    count = BankTransactions::Categorization.clear!(user, dry_run: dry_run)
    puts "#{dry_run ? "Would clear" : "Cleared"} #{count} transaction(s) of #{user.email_address}"
  end

  desc "Print Loans-category transactions not linked to a loan yet (read-only). EMAIL=... for another user"
  task unlinked_loans: :environment do
    puts BankTransactions::Categorization.unlinked_loan_transactions(user: acting_user)
  end

  desc "Link transactions to loans. ASSIGN=\"transaction_id=loan_id,...\" DRY_RUN=1 to preview. EMAIL=... for another user"
  task link_loans: :environment do
    dry_run = ENV["DRY_RUN"].present?
    result = BankTransactions::Categorization.link_loans(BankTransactions::Categorization.parse(ENV.fetch("ASSIGN")), dry_run: dry_run, user: acting_user)
    names = Loan.where(id: result.applied.values).pluck(:id, :name).to_h

    puts "#{dry_run ? "Would link" : "Linked"} #{result.applied.size} transactions"
    result.applied.values.tally.sort_by { |_, count| -count }.each { |id, count| puts "  #{count}\t#{names[id]}" }
    puts "Skipped (already linked, pending or missing): #{result.skipped.join(", ")}" if result.skipped.any?
  end
end

namespace :loans do
  desc "Print every loan with its balance today, whether it's being paid off, the investments it was taken for, its interest rate and its monthly goal (read-only)"
  task list: :environment do
    Loan.order(:id).includes(:financed_categories).each do |loan|
      puts [ loan.id, loan.name, loan.creditor, loan.balance&.to_s("F") || "unknown", loan.currency,
             loan.paying_off? ? "paying off" : nil, loan.financed_categories.map(&:name).join(", "),
             loan.interest_rate ? "#{loan.interest_rate.to_s("F")} %" : nil,
             loan.monthly_goal ? "#{loan.monthly_goal.to_s("F")} a month" : nil ].join("\t")
    end
  end

  desc "Mark a loan as one being paid off, for the debt payoff on the stats page (OFF=1 takes the mark off). LOAN=id"
  task paying_off: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    loan.update!(paying_off: ENV["OFF"].blank?)
    puts "#{loan.name}: #{loan.paying_off? ? "being paid off" : "not being paid off"}"
  end

  desc "Set a loan's yearly interest rate in percent (empty when it isn't known). LOAN=id RATE=4.25"
  task interest_rate: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    loan.update!(interest_rate: ENV.fetch("RATE").presence&.then { |rate| BigDecimal(rate) })
    puts "#{loan.name}: #{loan.interest_rate ? "#{loan.interest_rate.to_s("F")} % a year" : "interest rate not known"}"
  end

  desc "Set what is planned to be paid on a loan each month, in euros: 0 for a loan that isn't being paid, " \
       "empty for one paid with whatever is left after the planned ones. LOAN=id GOAL=300"
  task monthly_goal: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    loan.update!(monthly_goal: ENV.fetch("GOAL").presence&.then { |goal| BigDecimal(goal) })
    puts "#{loan.name}: #{loan.monthly_goal ? "#{loan.monthly_goal.to_s("F")} #{loan.currency} a month" : "no monthly goal"}"
  end

  desc "Set the investments a loan was taken for: its payments count against them on the stats page, split evenly. LOAN=id CATEGORIES=\"Apartment A,Apartment B\" (empty for none)"
  task finance: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    names = ENV.fetch("CATEGORIES").split(",").map(&:squish).reject(&:empty?)
    loan.finance!(names.map { |name| TransactionCategory.find_by!(user: loan.user, name:) })
    puts "#{loan.name}: taken for #{loan.financed_categories.reload.map(&:name).to_sentence.presence || "nothing"}"
  end

  desc "Print a loan's recorded balances, oldest first (read-only). LOAN=id"
  task balances: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    puts "# #{loan.name}: #{loan.balances.count} recorded balance(s)"
    puts "# on, balance, note"
    loan.balances.order(:on).each { |balance| puts [ balance.on, balance.balance.to_s("F"), balance.note ].join("\t") }
  end

  desc "Delete every recorded balance of a loan; its transactions stay. LOAN=id"
  task purge_balances: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    puts "#{loan.name}: deleted #{loan.balances.delete_all} recorded balance(s)"
  end

  desc "Record a loan's balance on a day (replaces one recorded for the same day). LOAN=id ON=2026-10-01 BALANCE=1234.56 NOTE=..."
  task record_balance: :environment do
    loan = Loan.find(ENV.fetch("LOAN"))
    balance = loan.balances.find_or_initialize_by(on: Date.iso8601(ENV.fetch("ON")))
    balance.update!(balance: BigDecimal(ENV.fetch("BALANCE")), note: ENV["NOTE"])
    puts "#{loan.name}: #{balance.balance.to_s("F")} #{loan.currency} on #{balance.on}"
  end
end
