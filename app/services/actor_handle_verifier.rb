# frozen_string_literal: true

# 他サーバのアカウントが名乗るハンドル(user@domain)が、そのアカウント(id)のものかを、WebFingerで折り返して確かめる
# (MastodonのActivityPub::ProcessAccountService#check_webfinger! と同じ確かめ方)。
# - ハンドルをWebFingerで引き、応答が同じハンドルを名乗り(subject)、アクターへのリンクが同じ id なら、そのハンドル
# - 応答が別のハンドルを名乗るときは、そのハンドルでもう1回だけ引く。応答が同じハンドルを名乗り、
#   同じ id を指していれば、そちらのハンドル(サーバが正式とするハンドル)
# - 応答が無い、別の id を指す、さらに別のハンドルを名乗るときは、確かめられなかったものとして nil
# subject の無い応答は、引いたハンドルを名乗ったものとして扱う。
# 取得はWebFingerService(SSRFの確かめ、転送先の確かめ)で行う
class ActorHandleVerifier
  def initialize(web_finger: WebFingerService.new)
    @web_finger = web_finger
  end

  # handle: AccountIdentifier。確かめられたハンドル(AccountIdentifier)か nil を返す
  def confirmed_handle(handle, ap_id)
    return nil unless askable?(handle)

    answer = @web_finger.lookup(handle.username, handle.domain)
    return nil unless answer

    named = named_handle(answer, handle)
    return nil unless named
    return (handle if answer.actor_uri == ap_id) if same?(named, handle)
    return nil unless askable?(named)

    answer = @web_finger.lookup(named.username, named.domain)
    return nil unless answer && answer.actor_uri == ap_id

    canonical = named_handle(answer, named)
    canonical if canonical && same?(canonical, named)
  end

  # 文書に書かれたハンドル(user@domain。先頭の acct: は付いていてもよい)を読む。読めない値は nil。
  # ドメインは、ドメインブロックやURLのホストと同じ形(小文字、国際化ドメイン名はPunycode)にそろえる
  def self.parse(value)
    handle = AccountIdentifier.parse_handle(value) if value.is_a?(String)
    handle && AccountIdentifier.new(handle.username, DomainBlock.normalize_domain_name(handle.domain))
  end

  private

  # 問い合わせてよいハンドルか。ユーザ名はMastodonと同じ形のものに限る。
  # このサーバのドメインと、ハンドルを失ったアカウントのドメインは、他サーバのアカウントのハンドルにならない
  def askable?(handle)
    return false if handle.nil? || AccountIdentifier.parse_handle(handle.to_s).nil?
    return false if handle.domain == Actor::INVALID_HANDLE_DOMAIN

    !handle.domain.casecmp?(Rails.application.config.activitypub.domain.to_s)
  end

  def named_handle(answer, asked)
    answer.subject.nil? ? asked : self.class.parse(answer.subject)
  end

  def same?(handle, other)
    handle.username.casecmp?(other.username) && handle.domain.casecmp?(other.domain)
  end
end
