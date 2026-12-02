namespace :subscriptions do
  # Every task here is the acting user's (EMAIL=..., default the owner; lib/tasks/acting_user.rake).

  desc "Print every subscription: id, on/off, name, counterparty, reference, usual amount, last paid, missing (read-only). EMAIL=..."
  task list: :environment do
    puts "# id, active, name, counterparty, reference, amount, last paid, state"
    today = Telegram::Format.today
    acting_user.subscriptions.order(:name).each do |subscription|
      status = subscription.status(today)
      puts [ subscription.id, subscription.active? ? "active" : "off", subscription.name, subscription.counterparty, subscription.reference,
             subscription.amount.to_s("F"), status.last_payment&.occurred_on, ("missing since #{status.expected_on}" if status.missing?) ].join("\t")
    end
  end

  desc "Create subscriptions from the acting user's payments that come a month apart (3+ in a row in the last year). DRY_RUN=1 to preview. EMAIL=..."
  task detect: :environment do
    dry_run = ENV["DRY_RUN"].present?
    found = BankTransactions::Subscriptions.detect!(acting_user, dry_run: dry_run)
    puts "#{dry_run ? "Would create" : "Created"} #{found.size} #{"subscription".pluralize(found.size)}"
    today = Telegram::Format.today
    found.each do |subscription|
      status = subscription.status(today)
      puts [ subscription.name, subscription.reference, subscription.amount.to_s("F"), "last paid #{status.last_payment.occurred_on}",
             ("missing since #{status.expected_on}" if status.missing?) ].join("\t")
    end
  end

  desc "Create a subscription for the acting user, or update the one with that name. NAME=... COUNTERPARTY=... AMOUNT=12.99 REFERENCE=... (COUNTERPARTY and AMOUNT can be left out when updating). EMAIL=..."
  task upsert: :environment do
    subscription = acting_user.subscriptions.find_or_initialize_by(name: ENV.fetch("NAME").squish)
    subscription.counterparty = ENV["COUNTERPARTY"] if ENV["COUNTERPARTY"].present?
    subscription.amount = BigDecimal(ENV["AMOUNT"]) if ENV["AMOUNT"].present?
    subscription.reference = ENV["REFERENCE"] if ENV.key?("REFERENCE")
    subscription.save!
    puts [ subscription.previously_new_record? ? "Created" : "Updated", subscription.id, subscription.name, subscription.amount.to_s("F") ].join("\t")
  end

  desc "Switch one of the acting user's subscriptions off (ID=...), e.g. a cancelled one, or back on (ID=... ON=1). EMAIL=..."
  task toggle: :environment do
    subscription = acting_user.subscriptions.find(ENV.fetch("ID"))
    subscription.update!(active: ENV["ON"].present?)
    puts "#{subscription.id}\t#{subscription.active? ? "active" : "off"}\t#{subscription.name}"
  end
end
