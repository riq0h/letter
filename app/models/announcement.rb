# frozen_string_literal: true

# サーバから所有者へのお知らせ。MastodonのAPIの Announcement(管理者が出すお知らせ)の形で出すが、
# 人が書くのではなく、所有者が知っておくべきサーバの出来事から作る:
# - 配送に失敗した日が重なり、配送を止めたサーバ(UnavailableServer)。その日に止めたサーバを1件にまとめる
# - リレーが購読の申し込みを断った(Reject)、または申し込んでから返事が無いまま日がたった
# - プッシュ通知の送り先が「もう届けられない」と答え、購読を外した
# 同じ出来事は event_key で見分け、重ねて出さない。出来事がもう当てはまらなくなったら(配送を再開した、
# リレーが承認したなど)取り下げる。RETENTION を過ぎたものは RefreshAnnouncementsJob が消す。
# 既読はアカウントごとに AnnouncementDismissal で覚える(MastodonのAnnouncementMuteと同じ)
class Announcement < ApplicationRecord
  # お知らせを残す期間。Phanpyは既読にする操作を持たず、残っているお知らせをすべて通知の画面の上に出すので、
  # 長くは残さない
  RETENTION = 14.days
  # リレーに購読を申し込んでから、返事(承認・拒否)が無いまま、この期間がたったら知らせる。
  # 多くのリレーはすぐに承認する。管理者が手で承認するリレーでも、ふつうは1日ほどで返事がある
  RELAY_UNANSWERED_AFTER = 3.days
  # 本文に入れる失敗の理由の長さ
  REASON_LENGTH = 200

  has_many :announcement_dismissals, dependent: :delete_all

  validates :content, presence: true

  scope :published, -> { where(published: true) }
  scope :chronological, -> { order(:published_at, :id) }
  # サーバの出来事から作ったもので、残す期間を過ぎたもの
  scope :expired, -> { where.not(event_key: nil).where(published_at: ...RETENTION.ago) }

  class << self
    # 配送を止めたサーバを知らせる。同じ日(日本時間)に止めたサーバは1件のお知らせにまとめ、止めるたびに
    # 一覧へ足す。足したら既読を外す(既読にしたあとで止めたサーバにも気づけるように)
    def delivery_stopped(domain)
      domain = UnavailableServer.normalize_domain_name(domain)
      now = Time.current
      key = "delivery_stopped:#{now.to_date.iso8601}"
      transaction do
        # 1回の配送で、いくつものサーバが同じ時に止まることがある。一覧を取りこぼさないよう、読む前に書いて
        # 書き込みのロックを取る(default_transaction_mode が :deferred なので、読んでから書くと、並んだ書き込みを
        # 待たずに失敗する)
        insert({ event_key: key, content: '', published: true, published_at: now, event_domains: [],
                 created_at: now, updated_at: now }, unique_by: :event_key)
        announcement = find_by!(event_key: key)
        next if announcement.event_domains.include?(domain)

        domains = announcement.event_domains + [domain]
        announcement.update_columns(event_domains: domains, content: delivery_stopped_content(domains), updated_at: now)
        announcement.announcement_dismissals.delete_all
      end
    rescue StandardError => e
      Rails.logger.warn "⚠️ Could not announce that delivery to #{domain} stopped: #{e.class}: #{e.message}"
      nil
    end

    # 配送を再開したサーバを、配送を止めたという知らせから外す。残るサーバが無ければ、知らせを取り下げる
    def delivery_resumed(domain)
      domain = UnavailableServer.normalize_domain_name(domain)
      transaction do
        stopped = where('EXISTS (SELECT 1 FROM json_each(announcements.event_domains) WHERE json_each.value = ?)', domain)
        # 読む前に書いて書き込みのロックを取る(delivery_stopped と同じ)
        next if stopped.update_all(updated_at: Time.current).zero?

        stopped.each do |announcement|
          domains = announcement.event_domains - [domain]
          if domains.empty?
            remove(where(id: announcement.id))
          else
            announcement.update_columns(event_domains: domains, content: delivery_stopped_content(domains))
          end
        end
      end
    rescue StandardError => e
      Rails.logger.warn "⚠️ Could not withdraw the announcement about #{domain}: #{e.class}: #{e.message}"
      nil
    end

    # リレーが購読の申し込みを断った
    def relay_rejected(relay)
      publish(relay_rejected_key(relay),
              "リレー #{relay.domain} が購読の申し込みを断りました。このリレーとは投稿を送り合いません。" \
              '申し込み直すときは、設定のリレーの画面(/config/relays)から購読してください。')
    end

    # リレーに購読を申し込んでから、返事が無いまま日がたった
    def relay_unanswered(relay)
      days = RELAY_UNANSWERED_AFTER.in_days.to_i
      publish(relay_unanswered_key(relay),
              "リレー #{relay.domain} に購読を申し込んでから#{days}日たちましたが、まだ返事がありません。" \
              '承認されるまで、このリレーへは投稿を送りません。管理者が手で承認するリレーでなければ、' \
              '設定のリレーの画面(/config/relays)で購読をやめてから申し込み直せます。')
    end

    # リレーの購読の状態が変わった。返事が無いという知らせはもう当てはまらない。
    # 断られたという知らせは、断られたままでなければ取り下げる
    def relay_state_changed(relay)
      keys = [relay_unanswered_key(relay)]
      keys << relay_rejected_key(relay) unless relay.rejected?
      withdraw(*keys)
    end

    def relay_removed(relay)
      withdraw(relay_unanswered_key(relay), relay_rejected_key(relay))
    end

    # この購読にはもう届けられないので、プッシュ通知の購読を外した。cause は理由:
    # :rejected(送り先が4xxで断った。code はその応答)、:unsubscribed(送り先が解除用URLで外すよう求めた)、
    # :invalid_keys(購読の暗号鍵が使えない)
    def web_push_removed(subscription, cause, code: nil)
      app = subscription.access_token&.application&.name.presence || '名前の分からないアプリ'
      host = endpoint_host(subscription.endpoint)
      to = host ? "送り先(#{host})" : '送り先'
      reason = case cause
               when :rejected then "#{to}が、この購読にはもう届けられないと答えたためです(HTTP #{code})。"
               when :unsubscribed then "#{to}から、この購読を外すよう求められたためです。"
               else '購読の暗号鍵が正しくなく、通知を暗号化できないためです。'
               end
      publish("web_push_removed:#{subscription.id}",
              "#{app} のプッシュ通知の購読を外しました。#{reason}" \
              'プッシュ通知が届かなくなっていたら、アプリでプッシュ通知を設定し直してください。')
    end

    # まだ出していない出来事なら、お知らせとして出す。本文はHTMLにして持つ(クライアントはHTMLとして描く)。
    # 出せなくても、呼び出した処理(配送の記録や受信の処理)は続ける
    def publish(event_key, text)
      return if exists?(event_key: event_key)

      # 公開と作成の時刻をそろえる(クライアントは更新の時刻が公開と違えば「更新した」と出す)
      now = Time.current
      create!(event_key: event_key, content: html([text]), published: true, published_at: now, created_at: now,
              updated_at: now)
    rescue ActiveRecord::RecordNotUnique
      nil
    rescue StandardError => e
      Rails.logger.warn "⚠️ Could not publish announcement #{event_key}: #{e.class}: #{e.message}"
      nil
    end

    def withdraw(*event_keys)
      remove(where(event_key: event_keys))
    rescue StandardError => e
      Rails.logger.warn "⚠️ Could not withdraw announcements #{event_keys.join(', ')}: #{e.class}: #{e.message}"
      0
    end

    # お知らせを、既読の記録と一緒に消す
    def remove(relation)
      transaction do
        AnnouncementDismissal.where(announcement_id: relation.select(:id)).delete_all
        relation.delete_all
      end
    end

    private

    def delivery_stopped_content(domains)
      reasons = UnavailableServer.where(domain: domains).pluck(:domain, :last_error_message).to_h
      relays = Relay.subscribed.map { |relay| UnavailableServer.normalize_domain_name(relay.domain) }
      relays = relays.select { |relay| domains.include?(relay) }.uniq
      paragraphs = [
        "次のサーバへの配送を止めました。どれも、配送に失敗した日が#{UnavailableServer::FAILURE_DAYS_THRESHOLD}日に達し、" \
        'そのあいだ一度も届かなかったためです。配送か受信に成功すれば自動で再開し、この一覧から外します。',
        domains.map { |domain| "#{domain}(最後の失敗: #{reason_text(reasons[domain])})" }
      ]
      paragraphs << "購読中のリレー(#{relays.join('、')})にも、投稿を送らなくなります。" if relays.any?
      html(paragraphs)
    end

    # 段落ごとに <p> にする。段落が行の配列なら、行を <br> でつなぐ。文字はすべてエスケープする
    def html(paragraphs)
      paragraphs.map { |lines| "<p>#{Array(lines).map { |line| ERB::Util.html_escape(line) }.join('<br>')}</p>" }.join
    end

    def relay_rejected_key(relay)
      "relay_rejected:#{relay.id}"
    end

    def relay_unanswered_key(relay)
      "relay_unanswered:#{relay.id}"
    end

    def endpoint_host(endpoint)
      URI.parse(endpoint.to_s).host
    rescue URI::InvalidURIError
      nil
    end

    def reason_text(message)
      message.to_s.squish.truncate(REASON_LENGTH).presence || '理由は記録されていません'
    end
  end
end
