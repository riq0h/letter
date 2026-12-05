# frozen_string_literal: true

# rate_limit の回数の記録先。呼ばれたときの Rails.cache(本番は Solid Cache)に書く。
# rate_limit の store: に Rails.cache を直接渡すと、クラスを読み込んだ時点のキャッシュに固定される
module RateLimitStore
  module_function

  def increment(...)
    Rails.cache.increment(...)
  end
end
