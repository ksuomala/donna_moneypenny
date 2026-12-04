namespace :receipts do
  # Every task here is the acting user's (EMAIL=..., default the owner; lib/tasks/acting_user.rake).

  desc "Print the latest receipts: id, status, time, merchant, total, lines, payment or error (read-only). LIMIT=20 EMAIL=..."
  task list: :environment do
    puts "# id, status, purchased at, merchant, total, lines, paid by transaction, error"
    acting_user.receipts.includes(:merchant, :bank_transactions).order(id: :desc).limit(ENV.fetch("LIMIT", 20).to_i).each do |receipt|
      puts [ receipt.id, receipt.status, receipt.purchased_at&.iso8601, receipt.merchant&.name, receipt.total&.to_s("F"), receipt.purchases.size,
             receipt.bank_transactions.map(&:id).join(","), receipt.error ].join("\t")
    end
  end

  desc "Print a receipt's lines: product, quantity, unit, unit price, price, discount (read-only). ID=... EMAIL=..."
  task show: :environment do
    receipt = acting_user.receipts.find(ENV.fetch("ID"))
    puts "# #{receipt.merchant&.name} (#{receipt.store}) #{receipt.purchased_at&.iso8601}: #{receipt.total&.to_s("F")} (#{receipt.status})"
    puts "# product id, name, quantity, unit, unit price, price, discount"
    receipt.purchases.each do |purchase|
      puts [ purchase.product_id, purchase.name, purchase.quantity.to_s("F"), purchase.unit, purchase.unit_price.to_s("F"),
             purchase.amount.to_s("F"), purchase.discount.to_s("F") ].join("\t")
    end
  end

  desc "Take in a receipt's file for the acting user and read it now. FILE=path EMAIL=..."
  task add: :environment do
    receipt = Receipt.receive!(File.binread(ENV.fetch("FILE")), user: acting_user, filename: File.basename(ENV.fetch("FILE")))
    receipt.read! if receipt.reading?
    puts [ receipt.id, receipt.status, receipt.merchant&.name, receipt.total&.to_s("F"), "#{receipt.purchases.size} lines", receipt.error ].join("\t")
  end

  desc "Read a receipt's stored file again, replacing its purchases (after a parser was improved). ID=... EMAIL=..."
  task reread: :environment do
    receipt = acting_user.receipts.find(ENV.fetch("ID"))
    receipt.read!
    puts [ receipt.id, receipt.status, receipt.merchant&.name, receipt.total&.to_s("F"), "#{receipt.purchases.size} lines", receipt.error ].join("\t")
  end

  desc "Link the receipts without a payment to their bank transactions, like after a sync"
  task match: :environment do
    Receipt.match_transactions!
  end

  desc "Delete one of the acting user's receipts with its purchases. ID=... EMAIL=..."
  task destroy: :environment do
    receipt = acting_user.receipts.find(ENV.fetch("ID"))
    receipt.destroy!
    puts "Deleted\t#{receipt.id}"
  end
end
