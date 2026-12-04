require "net/http"

module AssetPrices
  # Crypto prices in euros from CoinGecko's public API (https://docs.coingecko.com): no key, a
  # handful of requests a minute and nothing older than a year. coin is CoinGecko's id for the
  # coin, e.g. "bitcoin".
  class Coingecko
    BASE_URL = "https://api.coingecko.com/api/v3/"
    LABEL = "CoinGecko"
    PARAMS = %w[coin].freeze
    MAX_HISTORY = 364.days
    # Prices older than a day come an hour apart, so this far back always holds one.
    LOOKBACK = 3.hours

    # Callers get their source through Coingecko.for so tests can swap in a fake.
    class_attribute :factory, default: -> { new }

    def self.for = factory.call

    # What one coin cost at the time: the latest price the market had by then.
    def price_at(time, coin:)
      prices(from: time - LOOKBACK, to: time, coin:).max_by(&:first)&.last
    end

    # The prices between two times as { Time => BigDecimal }: five minutes apart over the last
    # day, an hour apart over up to 90 days and one a day (00:00 UTC) over more. Asked once:
    # the same question again is answered from what came back the first time.
    def prices(from:, to:, coin:)
      (@prices ||= {})[[ coin, from.to_i, to.to_i ]] ||= begin
        body = get("coins/#{URI.encode_www_form_component(coin)}/market_chart/range", vs_currency: "eur", from: from.to_i, to: to.to_i)

        body.fetch("prices").to_h { |milliseconds, price| [ Time.zone.at(milliseconds / 1000r), BigDecimal(price.to_s) ] }
      end
    rescue KeyError => e
      raise Error, "Unexpected CoinGecko response for #{coin}: #{e.message}"
    end

    private

    def get(path, params)
      uri = URI.join(BASE_URL, path)
      uri.query = URI.encode_www_form(params)

      response = Net::HTTP.get_response(uri)
      raise Error, "CoinGecko request #{path} failed (#{response.code}): #{response.body.to_s.truncate(200)}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue JSON::ParserError, SocketError, SystemCallError, Timeout::Error => e
      raise Error, "CoinGecko request #{path} failed: #{e.message}"
    end
  end
end
