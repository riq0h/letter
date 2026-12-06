# frozen_string_literal: true

# 他サーバの投稿のハッシュタグ(tag の Hashtag)を記録する。受信(Create)と取得(検索・返信の取り込み・
# ブーストの対象・ピン留め)で同じものを使う。
# 他サーバの投稿のタグは、本文からは探さず、送った側が tag に書いたものだけを付ける
# (MastodonのActivityPub::Activity::Create#process_hashtagと同じ)。
# 保存の失敗は呼び出す側(RemoteStatusImporter)に投げる。ロックの競合なら投稿ごとやり直し、それ以外ならタグだけを付けない
class RemoteHashtagRecorder
  # 1つの投稿に付けるハッシュタグの数の上限。超えた分は付けず、投稿は取り込む。Mastodonには上限が無い
  # (受け取る文書の大きさだけで決まる)。タグは投稿と同じトランザクションの中で1つずつ保存するので、
  # 1件の投稿でデータベースへの書き込みを長く止めないよう区切る。Mastodonの投稿(500字)に書ける数
  # (多くても170ほど)より多くしてある
  MAX_HASHTAGS = 200

  # tag に書かれたハッシュタグの名前を、文書の順に重なりを除いて上限の数まで返す。
  # Array()だと単一Hashのtagがペアの配列になり、ハッシュタグを取りこぼすので Array.wrap を使う
  def self.hashtag_names(object_data)
    Array.wrap(object_data['tag'])
         .select { |tag| tag.is_a?(Hash) && tag['type'] == 'Hashtag' && tag['name'].is_a?(String) }
         .pluck('name')
         .uniq
         .first(MAX_HASHTAGS)
  end

  def initialize(object)
    @object = object
  end

  def record(object_data)
    self.class.hashtag_names(object_data).each do |name|
      # 名前はMastodonと同じく、拒まずに正規化して受け取る(先頭の#やタグに使えない文字は落とす)。
      # 正規化しても名前にならないもの(数字だけなど)は付けない
      tag = Tag.find_or_create_by_display_name(name)
      next unless tag

      ObjectTag.find_or_create_by(object: @object, tag: tag)
    end
  end
end
