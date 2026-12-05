# frozen_string_literal: true

# 他サーバの投稿のハッシュタグ(tag の Hashtag)を記録する。受信(Create)と取得(検索・返信の取り込み・
# ブーストの対象・ピン留め)で同じものを使う。
# 他サーバの投稿のタグは、本文からは探さず、送った側が tag に書いたものだけを付ける
# (MastodonのActivityPub::Activity::Create#process_hashtagと同じ)
class RemoteHashtagRecorder
  def initialize(object)
    @object = object
  end

  def record(object_data)
    hashtag_names(object_data).each do |name|
      # 名前はMastodonと同じく、拒まずに正規化して受け取る(先頭の#やタグに使えない文字は落とす)。
      # 正規化しても名前にならないもの(数字だけなど)は付けない
      tag = Tag.find_or_create_by_display_name(name)
      next unless tag

      ObjectTag.find_or_create_by(object: @object, tag: tag)
    end
  rescue StandardError => e
    Rails.logger.error "Failed to record hashtags of #{@object.ap_id}: #{e.message}"
  end

  private

  # Array()だと単一Hashのtagがペアの配列になり、ハッシュタグを取りこぼすので Array.wrap を使う
  def hashtag_names(object_data)
    Array.wrap(object_data['tag'])
         .select { |tag| tag.is_a?(Hash) && tag['type'] == 'Hashtag' && tag['name'].is_a?(String) }
         .pluck('name')
  end
end
