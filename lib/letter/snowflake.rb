# frozen_string_literal: true

module Letter
  # Snowflake ID生成。ビットの構成はMastodonと同じ(48ビットのタイムスタンプ + 16ビットのシーケンス)。
  # 時刻の起点はMastodon(Unix epoch)と違うので、同じ時刻でもMastodonのIDとは値が違う。
  # 64ビット整数を文字列として扱う
  class Snowflake
    # エポック（2016年3月16日 00:00:00 UTC）
    EPOCH = Time.new(2016, 3, 16, 0, 0, 0, '+00:00').to_i * 1000

    # ビット配置
    TIMESTAMP_BITS = 48
    SEQUENCE_BITS = 16

    # マスク
    SEQUENCE_MASK = (1 << SEQUENCE_BITS) - 1

    # IDは文字列の列に入れ、文字列として大小を比べる。桁数の違うIDは時刻の順に並ばないので、
    # 過去の時刻から作るIDは、今のIDと同じ17桁になる時刻(2021年1月15日ごろ)より前には遡らせない
    MIN_SORTABLE_ID = 10**16
    MIN_SORTABLE_TIMESTAMP_MS = (MIN_SORTABLE_ID >> SEQUENCE_BITS) + 1
    # MIN_SORTABLE_TIMESTAMP_MS より古い時刻のIDを散らす幅(1日)。同じミリ秒に集めると、IDが重なりやすくなる
    OLDEST_SPREAD_MS = 86_400_000

    class << self
      # Snowflake IDを生成
      def generate
        timestamp_ms = current_timestamp
        sequence = generate_sequence

        # 48ビットタイムスタンプ + 16ビットシーケンス
        id = (timestamp_ms << SEQUENCE_BITS) | sequence
        id.to_s
      end

      # 過去の時刻(他サーバの投稿の投稿日時など)からIDを作る。IDの順が時刻の順になるので、後から取り込んだ
      # 古い投稿が、新しい投稿より上に並ばない(Mastodonの Snowflake.id_at と同じ考え方)。
      # 17桁にならないほど古い時刻は、17桁になる最も古い1日のどこかに置く(その中での順は時刻の順にならない)
      def generate_backdated(time)
        timestamp_ms = (time.to_f * 1000).to_i - EPOCH
        timestamp_ms = MIN_SORTABLE_TIMESTAMP_MS + SecureRandom.random_number(OLDEST_SPREAD_MS) if timestamp_ms < MIN_SORTABLE_TIMESTAMP_MS

        ((timestamp_ms << SEQUENCE_BITS) | generate_sequence).to_s
      end

      # 指定した時刻のSnowflake ID(検索などで、時刻の範囲をIDの範囲にするときの境界)。
      # 17桁にならないほど古い時刻は、17桁になる最も古い時刻にする。IDは文字列として大小を比べるので、
      # 桁の少ない境界は、17桁のIDと正しく比べられない(generate_backdated と同じ下限)
      def generate_at(timestamp, sequence: nil)
        timestamp_ms = [timestamp_to_ms(timestamp), MIN_SORTABLE_TIMESTAMP_MS].max
        sequence ||= generate_sequence

        id = (timestamp_ms << SEQUENCE_BITS) | sequence
        id.to_s
      end

      # Snowflake IDから時刻を抽出(ミリ秒まで。浮動小数を経ないので、境界がずれない)
      def extract_timestamp(snowflake_id)
        id = snowflake_id.to_i
        timestamp_ms = (id >> SEQUENCE_BITS) + EPOCH
        Time.at(timestamp_ms / 1000, timestamp_ms % 1000, :millisecond).utc
      end

      # Snowflake IDからシーケンス番号を抽出
      def extract_sequence(snowflake_id)
        id = snowflake_id.to_i
        id & SEQUENCE_MASK
      end

      # 時刻を、エポックからのミリ秒に変換する。エポックより前の時刻は負の値になる
      def timestamp_to_ms(timestamp)
        case timestamp
        when Time
          (timestamp.to_f * 1000).to_i - EPOCH
        when Integer
          (timestamp * 1000) - EPOCH
        else
          raise ArgumentError, "Invalid timestamp type: #{timestamp.class}"
        end
      end

      private

      # 現在時刻のミリ秒タイムスタンプを取得
      def current_timestamp
        ((Time.current.to_f * 1000).to_i - EPOCH).abs
      end

      # シーケンス番号を生成（16ビット）
      def generate_sequence
        SecureRandom.random_number(2**SEQUENCE_BITS)
      end
    end
  end
end
