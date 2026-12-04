# The signed-in user's assets are added and removed on the stats page.
class AssetsController < ApplicationController
  def create
    fields = params.expect(asset: [ :name, :quantity, :since, :price, :price_source, { price_source_params: {} } ])
    asset = Asset.add!(user: Current.user, name: fields[:name], price_source: fields[:price_source],
                       price_source_params: fields[:price_source_params].to_h.transform_values { |value| value.to_s.strip.downcase }.compact_blank.presence,
                       since: parse_date(fields[:since]), quantity: fields[:quantity], price: fields[:price])

    redirect_to stats_path, notice: "#{asset.name} added."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to stats_path, alert: "Asset not added: #{e.record.errors.full_messages.to_sentence}"
  rescue AssetPrices::Error => e
    redirect_to stats_path, alert: "Asset not added, its market price wasn't found: #{e.message}"
  end

  def destroy
    asset = Current.user.assets.find(params[:id])
    asset.destroy!
    redirect_to stats_path, notice: "#{asset.name} removed."
  end

  private

  def parse_date(value)
    Date.iso8601(value.to_s)
  rescue Date::Error
    Time.find_zone(Asset::TIME_ZONE).today
  end
end
