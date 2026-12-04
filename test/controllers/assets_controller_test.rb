require "test_helper"

class AssetsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(@user = users(:one))
    @today = Time.find_zone("Europe/Helsinki").today
  end

  test "requires signing in" do
    sign_out
    post assets_path, params: { asset: { name: "Car", quantity: 1 } }
    assert_redirected_to new_session_path
  end

  test "adds an asset with a price logged by hand" do
    post assets_path, params: { asset: { name: " Car ", quantity: "1", since: "2026-03-01", price: "12000", price_source: "", price_source_params: { coin: "" } } }

    assert_redirected_to stats_path
    assert_equal "Car added.", flash[:notice]
    asset = @user.assets.sole
    assert_equal [ "Car", nil, nil ], [ asset.name, asset.price_source, asset.price_source_params ]
    assert_equal [ 0, 12_000 ], [ asset.value_on(Date.new(2026, 2, 28)), asset.value_on(Date.new(2026, 3, 1)) ]
  end

  test "adds an asset priced from the market, with its price fetched" do
    MarketPricesStub.with(MarketPricesStub.new({ 5.minutes.ago => 60_000 })) do
      post assets_path, params: { asset: { name: "Bitcoin", quantity: "0.5", since: @today.iso8601, price_source: "coingecko", price_source_params: { coin: " Bitcoin " } } }
    end

    asset = @user.assets.sole
    assert_equal [ "coingecko", { "coin" => "bitcoin" } ], [ asset.price_source, asset.price_source_params ]
    assert_equal 30_000, asset.value_on(@today)
  end

  test "an asset the market doesn't know isn't added" do
    MarketPricesStub.with(MarketPricesStub.new(raises: AssetPrices::Error.new("coin not found"))) do
      assert_no_difference -> { Asset.count } do
        post assets_path, params: { asset: { name: "Bitcoin", quantity: "0.5", since: @today.iso8601, price_source: "coingecko", price_source_params: { coin: "bitcon" } } }
      end
    end

    assert_redirected_to stats_path
    assert_equal "Asset not added, its market price wasn't found: coin not found", flash[:alert]
  end

  test "an asset with a name already in use or a quantity that isn't a number isn't added" do
    @user.assets.create!(name: "Car")

    assert_no_difference -> { Asset.count } do
      post assets_path, params: { asset: { name: "Car", quantity: "1" } }
      assert_equal "Asset not added: Name has already been taken", flash[:alert]
      post assets_path, params: { asset: { name: "Boat", quantity: "one" } }
      assert_equal "Asset not added: Quantity is not a number", flash[:alert]
    end
  end

  test "removes one of the user's own assets only" do
    own = @user.assets.create!(name: "Car")
    theirs = users(:two).assets.create!(name: "Boat")

    delete asset_path(own)
    assert_redirected_to stats_path
    assert_equal "Car removed.", flash[:notice]
    assert_not Asset.exists?(own.id)

    delete asset_path(theirs)
    assert_response :not_found
    assert Asset.exists?(theirs.id)
  end
end
