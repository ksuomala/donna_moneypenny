require "test_helper"

class AssetRecordsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    sign_in_as(@user = users(:one))
    @zone = Time.find_zone("Europe/Helsinki")
    @car = @user.assets.create!(name: "Car")
    @car.record!(at: @zone.local(2026, 3, 1), quantity: 1, price: 12_000)
  end

  test "logs a price for an earlier day at its start" do
    post asset_records_path, params: { asset_id: @car.id, on: "2026-06-01", quantity: "", price: "11000" }

    assert_redirected_to stats_path
    assert_equal "Car logged.", flash[:notice]
    assert_equal [ @zone.local(2026, 6, 1), 11_000, "manual" ], @car.prices.order(:at).last.then { [ it.at, it.price, it.source ] }
    assert_equal 1, @car.quantities.count
    assert_no_enqueued_jobs
  end

  test "logs today's quantity, and has the market prices fetched for an asset with a source" do
    bitcoin = @user.assets.create!(name: "Bitcoin", price_source: "coingecko", price_source_params: { "coin" => "bitcoin" })

    assert_enqueued_with(job: FetchAssetPricesJob) do
      post asset_records_path, params: { asset_id: bitcoin.id, on: @zone.today.iso8601, quantity: "0.25", price: "" }
    end

    assert_equal BigDecimal("0.25"), bitcoin.quantity_on(@zone.today)
    assert_empty bitcoin.prices
  end

  test "logs nothing without a quantity or a price, or with one that isn't a number" do
    post asset_records_path, params: { asset_id: @car.id, on: "2026-06-01", quantity: "", price: "" }
    assert_equal "Nothing logged: give a quantity or a price.", flash[:alert]

    post asset_records_path, params: { asset_id: @car.id, on: "2026-06-01", quantity: "two", price: "11000" }
    assert_equal "Asset not logged: Quantity is not a number", flash[:alert]
    assert_equal [ 1, 1 ], [ @car.quantities.count, @car.prices.count ]
  end

  test "another user's asset can't be logged" do
    theirs = users(:two).assets.create!(name: "Boat")

    post asset_records_path, params: { asset_id: theirs.id, on: "2026-06-01", quantity: "2" }

    assert_response :not_found
    assert_empty theirs.quantities
  end
end
