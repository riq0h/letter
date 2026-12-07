# frozen_string_literal: true

# ドメインブロックの後で、そのドメインのアカウントとのフォロー関係を外し、相手のサーバにも伝える
# (Mastodonの AfterBlockDomainFromAccountService と同じ)。伝えないと相手側では関係が続いたままになり、
# フォローしていた相手の投稿が届き続け、相手のフォロワーには何も届かないまま「フォロー中」と表示される。
# そのドメインのアカウントのコレクションに載ることへの同意も取り消す
class AfterDomainBlockJob < ApplicationJob
  queue_as :default

  # ブロックの記録ではなくアカウントとドメインを受け取る(Mastodonと同じ)。実行までにブロックが
  # 解除されていても、ブロックした時点の関係は外す
  def perform(actor_id, domain)
    actor = Actor.find_by(id: actor_id, local: true)
    return unless actor

    # ハンドルのドメインか、id のホストが、そのドメインのアカウント
    accounts = Actor.covered_by_domain_block(domain).select(:id)

    # そのドメインからのフォローは、承認済みならフォロワーから外し、承認待ちなら断る(どちらもRejectを送る)
    Follow.where(target_actor: actor, actor_id: accounts).find_each do |follow|
      follow.accepted? ? follow.remove_follower! : follow.reject!
    end

    # そのドメインへのフォローは、Undoを送って外す。こちらから出した承認待ちの申請は残す(Mastodonと同じ)
    Follow.where(actor: actor, target_actor_id: accounts, accepted: true).find_each(&:unfollow!)

    # そのドメインの人のコレクションに載ることへの同意は、取り消して相手のサーバに伝える
    actor.feature_authorizations.where(collection_owner_id: accounts).find_each(&:revoke!)
  end
end
