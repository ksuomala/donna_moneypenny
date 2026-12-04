# Something owned outside the bank accounts, like bitcoin or a car. How much of it is held is
# logged from a day on (quantities) and what one unit is worth in euros at a time (prices), so
# its value is known on any day. Prices are logged by hand, or fetched from the market when
# price_source names one of AssetPrices::SOURCES; price_source_params is what that source needs
# to find this asset (e.g. the coin).
class Asset < ApplicationRecord
  include OwnedByUser

  TIME_ZONE = BankTransactions::NetWorth::TIME_ZONE

  HISTORY_MONTHS = 12

  # value is nil when something is held and no price is known; price is an AssetPrice.
  Holding = Data.define(:asset, :quantity, :price) do
    def value = quantity.zero? ? BigDecimal(0) : price && (quantity * price.price).round(2)
  end

  ValuePoint = Data.define(:date, :amount)

  # The category whose transactions are this asset's money in and out (assets:link): an
  # investment's, or an excluded one for what is paid into a holding.
  belongs_to :category, class_name: "TransactionCategory", optional: true
  has_many :quantities, class_name: "AssetQuantity", dependent: :destroy
  has_many :prices, class_name: "AssetPrice", dependent: :destroy

  normalizes :name, with: ->(name) { name.squish }
  normalizes :price_source, with: ->(source) { source.presence }

  validates :name, presence: true, uniqueness: { scope: :user_id }
  validates :price_source, inclusion: { in: AssetPrices::SOURCES.keys }, allow_nil: true
  validate :price_source_params_complete, if: :market_class
  validate :category_is_the_owners_and_not_spending, if: :category

  scope :with_market, -> { where.not(price_source: nil) }

  # Adds an asset held since a day, with a price per unit for one without a price source. One
  # with a source gets its market prices fetched first: nothing is added when that fails.
  def self.add!(since:, quantity:, price: nil, **attributes)
    transaction do
      create!(attributes).tap do |asset|
        asset.record!(at: since.in_time_zone(TIME_ZONE).beginning_of_day, quantity:, price:)
        asset.fetch_market_prices!
      end
    end
  end

  # What the assets were worth together at the end of each of the last twelve months and
  # today, oldest first, from the first month something was held. A day when one of them is
  # held without a known price is left out.
  def self.value_history(assets, today:)
    month = today.beginning_of_month
    dates = HISTORY_MONTHS.downto(1).map { |ago| month.months_ago(ago - 1) - 1 } + [ today ]
    points = dates.filter_map do |date|
      values = assets.map { |asset| asset.value_on(date) }
      ValuePoint.new(date:, amount: values.sum(BigDecimal(0))) if values.all?
    end
    points.drop_while { |point| point.amount.zero? }
  end

  # How much was held on a day: the latest quantity logged by then, nothing before the first.
  def quantity_on(date)
    quantities.where(on: ..date).order(:on).last&.quantity || BigDecimal(0)
  end

  # The latest price known at a time, nil before the first.
  def price_at(time)
    prices.where(at: ..time).order(:at).last
  end

  def holding_on(date)
    Holding.new(asset: self, quantity: quantity_on(date), price: price_at(date.in_time_zone(TIME_ZONE).end_of_day))
  end

  def value_on(date) = holding_on(date).value

  # Logs how much is held from the day of a time on and what one unit was worth at that time,
  # whichever is given. Replaces what was logged for the same day or time.
  def record!(at: Time.current, quantity: nil, price: nil)
    transaction do
      quantities.find_or_initialize_by(on: at.in_time_zone(TIME_ZONE).to_date).update!(quantity:) if quantity.present?
      prices.find_or_initialize_by(at:).update!(price:, source: "manual") if price.present?
    end
  end

  # What one unit cost on the market at a time, asked from the price source; nil without one.
  # Assets that share a market (FetchAssetPricesJob) ask it only once for the same thing.
  def price_from_market_at(time, market: self.market)
    market&.price_at(time, **market_params)
  end

  # Stores the market price now and, when they aren't there yet, one price a day since the
  # asset was first held, as far back as the source goes. Does nothing without a price source.
  def fetch_market_prices!(now: Time.current, market: self.market)
    return unless market

    if (held_from = quantities.minimum(:on)&.in_time_zone(TIME_ZONE)&.beginning_of_day) && held_from < now
      from = [ held_from, now - market_class::MAX_HISTORY ].max
      unless prices.market.where(at: ..from + 1.day).exists?
        daily = market.prices(from:, to: now, **market_params).group_by { |at, _| at.utc.to_date }.map { |_, day| day.min_by(&:first) }
        store_market_prices(daily)
      end
    end

    price = price_from_market_at(now, market:)
    store_market_prices([ [ now, price ] ]) if price
  end

  def market_class = AssetPrices::SOURCES[price_source]

  private

  def market = market_class&.for
  def market_params = price_source_params.to_h.slice(*market_class::PARAMS).symbolize_keys

  def store_market_prices(rows)
    return if rows.empty?

    # MySQL upserts on the unique (asset_id, at) index.
    AssetPrice.upsert_all(rows.map { |at, price| { asset_id: id, at:, price:, source: "market" } }, record_timestamps: true)
  end

  def category_is_the_owners_and_not_spending
    errors.add(:category, "must be the same user's") if category.user_id != user_id
    errors.add(:category, "must be an investment or left out of the stats") unless category.investment? || category.exclude_from_stats?
    errors.add(:category, "must be a sub-category") if category.children.exists?
  end

  def price_source_params_complete
    missing = market_class::PARAMS.reject { |param| price_source_params.to_h[param].present? }
    errors.add(:price_source, "needs #{missing.to_sentence}") if missing.any?
  end
end
