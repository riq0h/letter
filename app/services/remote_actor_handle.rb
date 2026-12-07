# frozen_string_literal: true

# 他サーバのアカウントの文書から、そのアカウントのハンドル(user@domain)を決める
# (MastodonのActivityPub::ProcessAccountService#extract_username_and_domain! に当たる)。
# アカウントを見分けるのは id(ap_id)で、ハンドルはその時々の名前として扱う。
# - 文書が名乗るハンドルは、webfinger(FEP-2c59)があればその値、無ければ preferredUsername と id のホスト
# - id のホストと違うドメインのハンドル、いまと違うハンドル、ほかのアカウントが持っているハンドルは、
#   WebFingerで折り返して確かめられたときだけ使う(ActorHandleVerifier)
# - 名乗るハンドルが変わっていなければ、WebFingerは引かない
class RemoteActorHandle
  def initialize(actor_data, uri)
    @data = actor_data
    @uri = uri
    @verifier = ActorHandleVerifier.new
  end

  # 知らない id の文書について、そのアカウントのハンドルと、それをWebFingerで確かめたか。
  # webfinger の値が確かめられなければ、preferredUsername と id のホストのハンドルにする。
  # そのハンドルをほかのアカウントが持っていて、WebFingerでも確かめられないときは、登録しない(Error)。
  # 確かめられたハンドルをほかのアカウントが持っているときの扱いは、呼び出す側(RemoteActorRecorder)が決める
  def for_new_actor
    claimed = claimed_handle
    confirmed = @verifier.confirmed_handle(claimed, @uri) if claimed && claimed != host_handle
    return [confirmed, true] if confirmed
    return [host_handle, false] if holders_of(host_handle).empty?

    confirmed = @verifier.confirmed_handle(host_handle, @uri)
    return [confirmed, true] if confirmed

    raise RemoteActorRecorder::Error,
          "Actor #{@uri} names itself #{host_handle}, which another account holds, and WebFinger does not confirm it"
  end

  # 既に知っているアカウントの、WebFingerで確かめたハンドル。文書が今と違うハンドルを名乗るときだけ確かめる。
  # 変わっていない・確かめられないときは nil(今の名前のまま)。
  # 確かめた結果が今のハンドルと同じこともある(id のホストのハンドルを名乗る文書で、サーバが正式とするハンドルが
  # 今のハンドルだったとき)。そのときも返すので、呼び出す側は id のホストを記録できる
  def change_for(actor)
    named_handles.each do |candidate|
      return nil if kept?(actor, candidate)

      confirmed = @verifier.confirmed_handle(candidate, @uri)
      return confirmed if confirmed
    end
    nil
  end

  # 文書が、今と違うハンドルを名乗っているか(WebFingerは引かない。確かめるまでは、変わったかどうかは決まらない)
  def changed_for?(actor)
    !kept?(actor, named_handles.first)
  end

  # このハンドルを持っている、ほかの(id の違う)他サーバのアカウント。古い(id の小さい)ものから。
  # ユーザ名の大文字小文字は区別しない(MastodonのAccount.find_remoteと同じ)
  def holders_of(handle)
    Actor.remote.where(domain: handle.domain).where('LOWER(username) = ?', handle.username.downcase)
         .where.not(ap_id: @uri).order(:id).to_a
  end

  private

  # 文書が名乗るハンドル。先のものから確かめる
  def named_handles
    [claimed_handle, host_handle].compact.uniq
  end

  # 文書の webfinger(FEP-2c59)の値。無い・読めない値なら nil
  def claimed_handle
    return @claimed_handle if defined?(@claimed_handle)

    @claimed_handle = ActorHandleVerifier.parse(@data['webfinger'])
  end

  # preferredUsername と id のホストのハンドル
  def host_handle
    @host_handle ||= begin
      name = @data['preferredUsername']
      name = File.basename(URI.parse(@uri).path.to_s) unless name.is_a?(String) && name.present?
      AccountIdentifier.new(name, ActivityPubOrigin.host_of(@uri))
    end
  end

  def holds?(actor, handle)
    actor.username == handle.username && actor.domain.to_s.casecmp?(handle.domain)
  end

  # そのハンドルを名乗る文書で、今の名前のままにするか。今のハンドルと同じとき。
  # もう1つは、ハンドルのドメインが id のホストと違うアカウント(WebFingerで確かめてハンドルのドメインが決まったもの)が、webfinger の無い文書で、
  # 同じユーザ名のまま id のホストのハンドルを名乗るとき(webfinger を出さないサーバのアカウントで、更新のたびに
  # WebFingerを引かないため)
  def kept?(actor, handle)
    return true if holds?(actor, handle)

    claimed_handle.nil? && !actor.invalid_handle? && actor.server_host.present? &&
      actor.username == handle.username && actor.server_host == handle.domain
  end
end
