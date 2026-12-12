# frozen_string_literal: true

# 表示をきっかけに積む先回りのジョブ(取り込んでいない他サーバのアバターの確認・絵文字の画像の取り込み)。
# キャッシュに印を付け、印が残っている間は同じジョブを積まない。
#
# 要求の中(DisplayPrefetchBatching が開く入れ物の中)では覚えるだけにして、要求の終わりにまとめて印を付けて積む。
# 1件ずつ積むと、キャッシュとキューのDBへ1件ごとに書きに行き、他サーバのアカウントや絵文字の多い一覧の応答が遅くなるため。
# まとめるときの印は、読む(read_multi)→ 書く(write_multi)の2回に分かれる。その間に、ほかの要求やジョブが
# 同じキーに印を付けると、同じジョブが2つ積まれうる(後から動く方は、取り込み済み・確かめ済みなら何もせずに終わる)。
# write_multi は上書きなので、その間にジョブが付けた長い印(画像の消えた絵文字の印)は、ここで付ける時間に縮む。
# まとめて積むのは ActiveJob.perform_all_later なので、ジョブの enqueue のコールバックは通らない。
#
# 要求の外(ジョブの中・ストリーミング・コンソール)では、その場で印を付け(unless_exist)、付いたときだけ積む。
class DisplayPrefetch < ActiveSupport::CurrentAttributes
  # 印のキー => [印を残す時間, ジョブ]。入れ物が開いていないときは nil
  attribute :pending

  class << self
    # ブロックの間に頼まれたジョブを覚え、ブロックを抜けて入れ物を閉じてから、まとめて積む。
    # 閉じてから積むので、積んでいる途中で頼まれたもの(ジョブがその場で動くテストなど)は、その場で積まれる。
    # 主DBのトランザクションの外(一番外側の around_action)で呼ぶ
    def batch(&)
      entries = {}
      set(pending: entries, &)
    ensure
      flush(entries)
    end

    # 印のキーがまだ無ければ、ブロックが返すジョブを積む(入れ物の中では覚えておく)。同じキーは最初の1件だけ。
    # ジョブはそのときだけ作る
    def enqueue(key:, expires_in:)
      if (entries = pending)
        entries[key] ||= [expires_in, yield]
      elsif Rails.cache.write(key, true, expires_in:, unless_exist: true)
        yield.enqueue
      end
    end

    private

    # 印の無いキーにだけ、印を残す時間ごとにまとめて印を付け、付いたもののジョブを1回で積む。
    # 印を付けてから積むので、積めなかったときは印が切れるまで積まれない(1件ずつ積むときと同じ)。
    # 積めなくても応答は壊さない
    def flush(entries)
      return if entries.blank?

      marked = Rails.cache.read_multi(*entries.keys).keys
      written = entries.except(*marked).group_by { |_, (expires_in, _)| expires_in }.flat_map do |expires_in, group|
        keys = group.map(&:first)
        Rails.cache.write_multi(keys.index_with(true), expires_in:) ? keys : []
      end
      return if written.empty?

      ActiveJob.perform_all_later(entries.values_at(*written).map(&:last))
    rescue StandardError => e
      Rails.logger.warn "Display prefetch enqueue failed (#{entries.size} keys requested): #{e.class}: #{e.message}"
    end
  end
end
