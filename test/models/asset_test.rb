require "test_helper"

class AssetTest < ActiveSupport::TestCase
  ZONE = Time.find_zone("Europe/Helsinki")

  setup do
    @car = Asset.create!(name: "Car")
    @bitcoin = Asset.create!(name: "Bitcoin", price_source: "coingecko", price_source_params: { "coin" => "bitcoin" })
  end

  test "the quantity held on a day is the latest one logged by then, nothing before the first" do
    @bitcoin.record!(at: ZONE.local(2026, 3, 1, 12), quantity: "0.5")
    @bitcoin.record!(at: ZONE.local(2026, 6, 1, 12), quantity: "0.75")

    assert_equal 0, @bitcoin.quantity_on(Date.new(2026, 2, 28))
    assert_equal BigDecimal("0.5"), @bitcoin.quantity_on(Date.new(2026, 5, 31))
    assert_equal BigDecimal("0.75"), @bitcoin.quantity_on(Date.new(2026, 6, 1))
  end

  test "the value on a day is the quantity held at the latest price by the end of that day" do
    @car.record!(at: ZONE.local(2026, 3, 1, 9), quantity: 1, price: 12_000)
    @car.record!(at: ZONE.local(2026, 6, 1, 18), price: "11000.50")

    assert_equal 0, @car.value_on(Date.new(2026, 2, 28))
    assert_equal 12_000, @car.value_on(Date.new(2026, 5, 31))
    assert_equal BigDecimal("11000.5"), @car.value_on(Date.new(2026, 6, 1))
    assert_equal [ 1, BigDecimal("11000.5"), "manual" ], @car.holding_on(Date.new(2026, 7, 1)).then { [ it.quantity, it.price.price, it.price.source ] }
  end

  test "an asset links to the category its money moves through, and several can share it" do
    investment = TransactionCategory.create!(name: "Investment", kind: :investment)
    flat = TransactionCategory.create!(name: "Apartment A", kind: :investment, parent: investment)
    holdings = TransactionCategory.create!(name: "Assets", exclude_from_stats: true)
    coins = TransactionCategory.create!(name: "Bitcoin", exclude_from_stats: true, parent: holdings)
    wallet = Asset.create!(name: "Second wallet", category: coins)

    @bitcoin.update!(category: coins)
    @car.update!(category: flat)
    assert_equal [ @bitcoin, wallet ], coins.assets.order(:id)

    assert_not @car.update(category: investment), "a category with sub-categories only groups them"
    assert_not @car.update(category: TransactionCategory.create!(name: "Groceries", kind: :expense))
    theirs = TransactionCategory.create!(name: "Apartment C", kind: :investment, user: User.where.not(id: User.owner.id).first)
    assert_not @car.update(category: theirs)

    flat.destroy!
    assert_nil @car.reload.category
  end

  test "the value history is the assets' total at each month's end and today, from when something was held" do
    @car.record!(at: ZONE.local(2026, 9, 10), quantity: 1, price: 12_000)
    @car.record!(at: ZONE.local(2026, 11, 20), price: 11_000)
    @bitcoin.record!(at: ZONE.local(2026, 10, 15), quantity: "0.5")
    @bitcoin.prices.create!(at: ZONE.local(2026, 11, 1), price: 60_000, source: "market")

    history = Asset.value_history([ @car, @bitcoin ], today: Date.new(2026, 12, 4))

    # Nothing held before September; October is left out, the bitcoin had no price yet.
    assert_equal [ [ Date.new(2026, 9, 30), 12_000 ], [ Date.new(2026, 11, 30), 41_000 ], [ Date.new(2026, 12, 4), 41_000 ] ],
                 history.map { [ it.date, it.amount ] }
    assert_empty Asset.value_history([], today: Date.new(2026, 12, 4))
  end

  test "something held without a price has no known value" do
    @car.record!(at: ZONE.local(2026, 3, 1, 9), quantity: 1)
    @car.record!(at: ZONE.local(2026, 4, 1, 9), price: 12_000)

    assert_nil @car.value_on(Date.new(2026, 3, 15))
    assert_equal 12_000, @car.value_on(Date.new(2026, 4, 1))
  end

  test "logging again for the same day or time replaces what was logged" do
    at = ZONE.local(2026, 3, 1, 9)
    @car.record!(at:, quantity: 1, price: 12_000)
    @car.record!(at: at + 3.hours, quantity: 2)
    @car.record!(at:, price: 13_000)

    assert_equal [ [ Date.new(2026, 3, 1), 2 ] ], @car.quantities.pluck(:on, :quantity)
    assert_equal [ 13_000 ], @car.prices.pluck(:price)
  end

  test "a quantity or price that isn't a number isn't logged" do
    assert_raises(ActiveRecord::RecordInvalid) { @car.record!(quantity: "a lot") }
    assert_raises(ActiveRecord::RecordInvalid) { @car.record!(quantity: 1, price: -5) }
    assert_equal 0, AssetQuantity.count
  end

  test "a price source has to be a known one, with what it needs to find the asset" do
    assert_not Asset.new(name: "Gold", price_source: "bank vault").valid?
    asset = Asset.new(name: "Ether", price_source: "coingecko")
    assert_not asset.valid?
    assert_equal [ "Price source needs coin" ], asset.errors.full_messages
    assert Asset.new(name: "Gold", price_source: "").valid?, "no source"
  end

  test "the market price at a time is the latest one the source had by then, nil without a source" do
    noon = Time.utc(2026, 11, 1, 12)
    MarketPricesStub.with(MarketPricesStub.new({ noon - 4.hours => 50_000, noon - 2.hours => 61_000, noon - 1.hour => 62_000, noon + 1.hour => 70_000 })) do |market|
      assert_equal 62_000, @bitcoin.price_from_market_at(noon)
      assert_equal [ [ "bitcoin", noon - 3.hours, noon ] ], market.requests
      assert_nil @car.price_from_market_at(noon)
    end
  end

  test "fetching market prices stores one a day since the asset was first held, once, and the price now" do
    now = Time.utc(2026, 11, 3, 15)
    @bitcoin.record!(at: Time.utc(2026, 11, 1, 10), quantity: "0.5")
    prices = { Time.utc(2026, 11, 1) => 60_000, Time.utc(2026, 11, 1, 12) => 60_500, Time.utc(2026, 11, 2) => 61_000,
               Time.utc(2026, 11, 3) => 62_000, Time.utc(2026, 11, 3, 14, 55) => 63_000 }

    MarketPricesStub.with(MarketPricesStub.new(prices)) do |market|
      @bitcoin.fetch_market_prices!(now:)

      assert_equal [ ZONE.local(2026, 11, 1), now - 3.hours ], market.requests.map(&:second)
      assert_equal [ [ Time.utc(2026, 11, 1), 60_000 ], [ Time.utc(2026, 11, 2), 61_000 ], [ Time.utc(2026, 11, 3), 62_000 ], [ now, 63_000 ] ],
                   @bitcoin.prices.market.order(:at).pluck(:at, :price)
      assert_equal 30_500, @bitcoin.value_on(Date.new(2026, 11, 2))
      assert_equal 31_500, @bitcoin.value_on(Date.new(2026, 11, 3))

      @bitcoin.fetch_market_prices!(now: now + 1.hour)
      assert_equal 3, market.requests.size, "the days already stored aren't asked for again"
      assert_equal 5, @bitcoin.prices.count
    end
  end

  test "market history goes only as far back as the source does, and an asset without a source fetches nothing" do
    now = Time.utc(2026, 11, 3, 15)
    @bitcoin.record!(at: Time.utc(2024, 1, 1, 10), quantity: 1)

    MarketPricesStub.with do |market|
      @bitcoin.fetch_market_prices!(now:)
      @car.fetch_market_prices!(now:)

      assert_equal [ now - 364.days, now - 3.hours ], market.requests.map(&:second)
      assert_empty @bitcoin.prices
    end
  end

  test "adding an asset logs its quantity and price from the day it was held" do
    asset = Asset.add!(name: "Boat", since: Date.new(2026, 5, 1), quantity: "1", price: "8000")

    assert_equal 0, asset.value_on(Date.new(2026, 4, 30))
    assert_equal 8_000, asset.value_on(Date.new(2026, 5, 1))
  end

  test "an asset whose market price can't be fetched isn't added" do
    MarketPricesStub.with(MarketPricesStub.new(raises: AssetPrices::Error.new("coin not found"))) do
      assert_no_difference -> { Asset.count }, -> { AssetQuantity.count } do
        assert_raises(AssetPrices::Error) do
          Asset.add!(name: "Ether", price_source: "coingecko", price_source_params: { "coin" => "ehter" }, since: Date.new(2026, 5, 1), quantity: 2)
        end
      end
    end
  end

  test "removing an asset removes what was logged for it" do
    @car.record!(quantity: 1, price: 12_000)

    assert_difference -> { AssetQuantity.count } => -1, -> { AssetPrice.count } => -1 do
      @car.destroy!
    end
  end
end
