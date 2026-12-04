namespace :assets do
  # Every task here is the acting user's (EMAIL=..., default the owner; lib/tasks/acting_user.rake).

  desc "Print every asset: id, name, quantity, price, when the price is from, value, price source, category (read-only). EMAIL=..."
  task list: :environment do
    puts "# id, name, quantity, price, price at, value, price source, category"
    today = Time.find_zone(Asset::TIME_ZONE).today
    acting_user.assets.includes(:category).order(:name).each do |asset|
      holding = asset.holding_on(today)
      puts [ asset.id, asset.name, holding.quantity.to_s("F"), holding.price&.price&.to_s("F"), holding.price&.at&.iso8601,
             holding.value&.to_s("F") || "unknown", [ asset.price_source, *asset.price_source_params.to_h.values ].compact.join(" "),
             asset.category&.name ].join("\t")
    end
  end

  desc "Add an asset for the acting user. NAME=Bitcoin QUANTITY=0.5 SINCE=2026-03-01 (default today); " \
       "SOURCE=coingecko COIN=bitcoin for a market price, or PRICE=... of one unit in euros. EMAIL=..."
  task create: :environment do
    source = ENV["SOURCE"].presence
    params = AssetPrices::SOURCES.fetch(source)::PARAMS.index_with { |param| ENV.fetch(param.upcase).strip.downcase } if source
    since = ENV["SINCE"].present? ? Date.iso8601(ENV["SINCE"]) : Time.find_zone(Asset::TIME_ZONE).today
    asset = Asset.add!(user: acting_user, name: ENV.fetch("NAME"), price_source: source, price_source_params: params,
                       since: since, quantity: ENV.fetch("QUANTITY"), price: ENV["PRICE"])
    puts [ "Created", asset.id, asset.name, asset.value_on(Time.find_zone(Asset::TIME_ZONE).today)&.to_s("F") || "unknown" ].join("\t")
  end

  desc "Log how much of an asset is held from a day on and/or what one unit was worth then (replaces the same day's quantity). " \
       "ASSET=id QUANTITY=... PRICE=... AT=2026-12-04 or 2026-12-04T15:30 (default now). EMAIL=..."
  task record: :environment do
    asset = acting_user.assets.find(ENV.fetch("ASSET"))
    at = ENV["AT"].present? ? Time.find_zone(Asset::TIME_ZONE).parse(ENV["AT"]) : Time.current
    abort "Give QUANTITY=... or PRICE=..." if ENV["QUANTITY"].blank? && ENV["PRICE"].blank?
    asset.record!(at: at, quantity: ENV["QUANTITY"], price: ENV["PRICE"])
    asset.fetch_market_prices! if ENV["QUANTITY"].present?
    puts [ "Logged", asset.id, asset.name, at.iso8601, ENV["QUANTITY"], ENV["PRICE"] ].join("\t")
  end

  desc "Link an asset to the category whose transactions are its money in and out (empty to unlink). " \
       "ASSET=id CATEGORY=\"Apartment A\" EMAIL=..."
  task link: :environment do
    asset = acting_user.assets.find(ENV.fetch("ASSET"))
    name = ENV.fetch("CATEGORY").squish
    asset.update!(category: name.presence && acting_user.transaction_categories.find_by!(name:))
    puts "#{asset.name}: #{asset.category ? "linked to #{asset.category.name}" : "not linked"}"
  end

  desc "Print an asset's logged quantities and its prices, oldest first (read-only). ASSET=id LIMIT=30 prices (default). EMAIL=..."
  task history: :environment do
    asset = acting_user.assets.find(ENV.fetch("ASSET"))
    puts "# #{asset.name}: on, quantity"
    asset.quantities.order(:on).each { |quantity| puts [ quantity.on, quantity.quantity.to_s("F") ].join("\t") }
    puts "# at, price, source"
    asset.prices.order(at: :desc).limit(ENV.fetch("LIMIT", 30).to_i).reverse_each { |price| puts [ price.at.iso8601, price.price.to_s("F"), price.source ].join("\t") }
  end

  desc "Fetch and store the market prices of every asset with a price source, like the job"
  task fetch_prices: :environment do
    FetchAssetPricesJob.perform_now
  end

  desc "Print what one unit of an asset cost on the market at a time, without storing it (read-only). ASSET=id AT=2026-11-01T12:00 (default now). EMAIL=..."
  task market_price: :environment do
    asset = acting_user.assets.find(ENV.fetch("ASSET"))
    at = ENV["AT"].present? ? Time.find_zone(Asset::TIME_ZONE).parse(ENV["AT"]) : Time.current
    puts [ asset.name, at.iso8601, asset.price_from_market_at(at)&.to_s("F") || "no price source" ].join("\t")
  end

  desc "Delete one of the acting user's assets with everything logged for it. ASSET=id EMAIL=..."
  task destroy: :environment do
    asset = acting_user.assets.find(ENV.fetch("ASSET"))
    asset.destroy!
    puts "Deleted\t#{asset.id}\t#{asset.name}"
  end
end
