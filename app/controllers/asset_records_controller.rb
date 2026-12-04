# Logs how much of one of the signed-in user's assets is held from a day on, and what one unit
# was worth that day, from the stats page.
class AssetRecordsController < ApplicationController
  def create
    asset = Current.user.assets.find(params.expect(:asset_id))
    quantity, price = params.values_at(:quantity, :price)
    return redirect_to stats_path, alert: "Nothing logged: give a quantity or a price." if quantity.blank? && price.blank?

    asset.record!(at: parse_day(params[:on]), quantity:, price:)
    # An earlier first day needs its market prices too.
    FetchAssetPricesJob.perform_later if quantity.present? && asset.market_class
    redirect_to stats_path, notice: "#{asset.name} logged."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to stats_path, alert: "Asset not logged: #{e.record.errors.full_messages.to_sentence}"
  end

  private

  # Today is logged at the time it is now, an earlier day at its start.
  def parse_day(value)
    zone = Time.find_zone(Asset::TIME_ZONE)
    day = Date.iso8601(value.to_s)
    day == zone.today ? zone.now : day.in_time_zone(zone)
  rescue Date::Error
    zone.now
  end
end
