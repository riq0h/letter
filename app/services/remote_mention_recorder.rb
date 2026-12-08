# frozen_string_literal: true

# 他サーバの投稿のメンション(tag の Mention)を記録する。受信(Create)・取得(検索・返信の取り込み・ブーストの対象・
# ピン留め)・編集(Update)で同じものを使う。
# Mastodonと同じく、メンションされた人を全員記録する(他サーバのアカウントは MAX_MENTIONS まで)。APIの mentions に
# 全員が出るので、クライアントは返信の宛先に作者以外の参加者も入れられる。
# - 知っているアカウントは、その場で記録する。こちらのユーザへのメンションは、記録したときに通知を作る
#   (通知を作るのはこちらのユーザ宛てだけ。NotificationCreation)
# - 知らないアカウントは、投稿を取り込む処理の中では相手のサーバへ取りに行かず、少し後にジョブ(ResolveMentionJob)で
#   取りに行ってから記録する(Mastodonは取り込みの中でまず取りに行き、取れなかったものだけを MentionResolveWorker で
#   取り直す)。ただし、リレーから届いた投稿(数が多い)と、ピン留めとして取り込んだ投稿(取りに行ったアカウントのピン留めを
#   取り込み、そのメンションの相手をまた取りに行く、という取り込みが続かないように)では取りに行かず、
#   知っているアカウントだけを記録する。こちらのユーザがドメインブロックしているサーバのアカウントも取りに行かない
class RemoteMentionRecorder
  # 取りに行くまでの待ち時間(秒)。一度に取りに行かないようにばらつかせる(MastodonのMentionResolveWorkerと同じ)
  RESOLVE_DELAY = (30...600)
  # 1つの投稿から記録する、他サーバのアカウントへのメンションの数の上限。文書の順にこの数までを記録し、知らない
  # アカウントはこの中から取りに行く。超えた分は記録せず、投稿は取り込む。こちらのユーザへのメンションは、数に入れずに
  # 必ず記録する。Mastodonは、1つのリクエストで新しく知るアカウントを400までにしている
  # (ProcessAccountServiceのDISCOVERIES_PER_REQUEST。知っているアカウントへのメンションは数えない)。その2倍
  MAX_MENTIONS = 800

  def initialize(object)
    @object = object
  end

  # tag のメンションを記録する。prune: true(編集を受けたとき)は、tag から外れた他サーバのアカウントへの
  # メンションを消す(MastodonのUpdateの処理と同じく、APIの mentions に出さない)。
  # こちらのユーザへのメンションは、外れても消さない(Mastodonも記録を残す。見えていた投稿を見えなくしないため)。
  # notify: false のときは、こちらのユーザへのメンションを記録しても通知を作らない(古い投稿を取得したとき)
  def record(object_data, prune: false, notify: true)
    hrefs = mention_hrefs(object_data)
    known = Actor.where(ap_id: hrefs).index_by(&:ap_id)

    # 文書の順に記録し(APIの mentions の並び)、こちらのユーザへの通知は全員を記録してから作る。その通知を作るかどうかは、
    # 投稿がメンションしているほかの相手も見て決める(Notification.blocked_mention?)
    mentions = hrefs.filter_map { |href| known[href] }.map { |actor| record_actor(actor, notify: false) }
    mentions.each { |mention| mention.notify! if mention&.previously_new_record? } if notify
    resolve_later(hrefs - known.keys)
    remove_other_remote_mentions(known.values) if prune
  rescue StandardError => e
    Rails.logger.error "Failed to record mentions of #{@object.ap_id}: #{e.message}"
  end

  # メンションを1件記録する。同じメンションが先に記録されていれば(同じ投稿を扱う別の処理)、それを使う。
  # 1件が失敗しても、ほかのメンションの記録は続ける
  def record_actor(actor, notify: true)
    Mention.find_or_create_by(object: @object, actor: actor) do |mention|
      mention.ap_id = "#{@object.ap_id}#mention-#{actor.id}"
      mention.skip_notification = !notify
    end
  rescue ActiveRecord::RecordNotUnique
    Mention.find_by(object: @object, actor: actor)
  rescue StandardError => e
    Rails.logger.error "Failed to record mention of #{actor.ap_id} in #{@object.ap_id}: #{e.message}"
    nil
  end

  private

  # メンションの相手のURIを、文書の順に重なりを除いて返す。このサーバのURIはすべて、それ以外は上限の数まで
  def mention_hrefs(object_data)
    hrefs = Array.wrap(object_data['tag'])
                 .select { |tag| tag.is_a?(Hash) && tag['type'] == 'Mention' && tag['href'].is_a?(String) }
                 .filter_map { |tag| tag['href'].presence }
                 .uniq
    local, others = hrefs.partition { |href| local_uri?(href) }
    hrefs & (local + others.first(MAX_MENTIONS))
  end

  def resolve_later(hrefs)
    return unless resolve_unknown?

    candidates = hrefs.select { |href| remote_uri?(href) }
    blocked = blocked_domains(candidates)
    candidates.reject { |href| blocked.include?(ActivityPubOrigin.host_of(href)) }.each do |href|
      ResolveMentionJob.set(wait: rand(RESOLVE_DELAY).seconds).perform_later(@object.id, href)
    end
  end

  # こちらのユーザがドメインブロックしているサーバ(ブロックはドメインの完全一致で見る。Actor#domain_blocking? と同じ)
  def blocked_domains(hrefs)
    hosts = hrefs.filter_map { |href| ActivityPubOrigin.host_of(href) }.uniq
    hosts.empty? ? [] : DomainBlock.where(domain: hosts).distinct.pluck(:domain)
  end

  # リレーから届いた投稿と、ピン留めとして取り込んだ投稿では、知らないアカウントを取りに行かない
  def resolve_unknown?
    @object.relay_id.blank? && !@object.is_pinned_only
  end

  # http(s)の、このサーバ以外のURI(このサーバのアカウントは、すべて知っている)
  def remote_uri?(href)
    ActivityPubOrigin.host_of(href).present? && !local_uri?(href)
  end

  def local_uri?(href)
    ActivityPubOrigin.same_host?(href, Rails.application.config.activitypub.base_url)
  end

  def remove_other_remote_mentions(current_actors)
    @object.mentions.where.not(actor_id: current_actors.map(&:id))
           .where(actor_id: Actor.remote.select(:id))
           .delete_all
  end
end
