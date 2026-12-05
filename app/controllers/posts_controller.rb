# frozen_string_literal: true

class PostsController < ApplicationController
  include ActivityPubRequestHandling

  # 投稿のページは同じURLでHTMLとActivityPubのJSONを出し分けるので、見つからないときも含めて Vary: Accept を付ける
  before_action -> { response.headers['Vary'] = 'Accept' }, only: :show_html
  before_action :set_post, only: %i[show_html embed]
  skip_after_action :set_x_frame_options, only: :embed

  # GET /users/{username}/posts/{id}
  # ActivityPubリクエストかフロントエンドリダイレクトかを判定
  def redirect_to_frontend
    username = params[:username]
    id = params[:id]

    # ActivityPubクライアントの場合はJSONレスポンスを返す
    if activitypub_request?
      render_activitypub_object(username, id)
    else
      # ブラウザアクセスの場合はフロントエンドにリダイレクト
      redirect_to post_html_path(username: username, id: id), status: :moved_permanently
    end
  end

  # GET /@{username}/{id}
  # HTML表示用。ActivityPubの取得(Acceptがactivity+json・ld+json)には、投稿のJSONを返す。
  # ブラウザのアドレスバーにある投稿のURLを、他サーバの検索欄に貼っても見つかるように(Mastodonと同じ)
  def show_html
    return render_activitypub_post if strict_activitypub_request?

    @actor = @post.actor
    @media_attachments = @post.media_attachments.includes(:actor)
    # Misskey系から受信した絵文字リアクションの集約(多い順)。プレーンなふぁぼは含まない
    @reaction_groups = @post.favourites.where.not(reaction: [nil, ''])
                            .includes(:actor)
                            .group_by(&:reaction)
                            .sort_by { |_, favs| -favs.size }

    setup_meta_tags
  end

  # GET /@{username}/{id}/embed
  # 埋め込み用
  def embed
    @actor = @post.actor
    @media_attachments = @post.media_attachments.includes(:actor)

    expires_in 3.minutes, public: true
    render layout: 'embedded'
  end

  private

  # 他サーバへ渡すのは公開・未収載の投稿だけ。投稿者本人がログインしていても、非公開の投稿は渡さない
  def render_activitypub_post
    return render json: { error: 'Object not found' }, status: :not_found unless @post.publicly_accessible?

    render json: ActivityPubObjectSerializer.new(@post).to_activitypub, content_type: 'application/activity+json'
  end

  def render_activitypub_object(username, id)
    actor = Actor.local.find_by(username: username)
    unless actor
      render json: { error: 'Actor not found' }, status: :not_found
      return
    end

    object = ActivityPubObject.where(actor: actor)
                              .where(local: true)
                              .find_by(id: id)
    # 非公開投稿は存在を明かさず404(認証なしの取得は公開・未収載のみ)
    unless object&.publicly_accessible?
      render json: { error: 'Object not found' }, status: :not_found
      return
    end

    # ActivityPubObjectSerializerを使用してシリアライズ
    serialized = ActivityPubObjectSerializer.new(object).to_activitypub
    render json: serialized, content_type: 'application/activity+json'
  end

  def setup_meta_tags
    title = truncate(@post.content_plaintext, length: 60)
    description = truncate(@post.content_plaintext, length: 160)

    configure_meta_tags(title, description)
  end

  def configure_meta_tags(title, description)
    image_url = @post.media_attachments.first&.url || @actor.avatar_url

    @meta_tags = {
      title: title,
      description: description,
      og: build_og_tags(description, image_url),
      twitter: build_twitter_tags(description, image_url)
    }
  end

  def build_og_tags(description, image_url)
    {
      title: "#{@actor.display_name} (@#{@actor.username})",
      description: description,
      type: 'article',
      url: @post.public_url,
      image: image_url
    }
  end

  def build_twitter_tags(description, image_url)
    {
      card: @post.media_attachments.any? ? 'summary_large_image' : 'summary',
      title: "#{@actor.display_name} (@#{@actor.username})",
      description: description,
      image: image_url
    }
  end

  def set_post
    username = params[:username]
    id_param = params[:id]

    actor = find_actor(username)
    return unless actor

    @post = find_post(actor, id_param)
    render_not_found unless @post && viewable_post?(@post)
  end

  # 公開・未収載は誰でも閲覧可。フォロワー限定・DMは投稿者本人のログイン時のみ(Webページのみ)。
  # 埋め込みは公開キャッシュされるため本人であっても非公開投稿は出さない
  def viewable_post?(post)
    return true if post.publicly_accessible?
    return false if action_name == 'embed'

    if current_user.present? && current_user == post.actor
      response.headers['Cache-Control'] = 'private, no-store'
      return true
    end

    false
  end

  def find_actor(username)
    actor = Actor.local.find_by(username: username)
    render_not_found unless actor
    actor
  end

  def find_post(actor, id_param)
    # ローカル投稿のみ対象
    ActivityPubObject.where(actor: actor)
                     .where(local: true)
                     .find_by(id: id_param)
  end

  def render_not_found
    render plain: 'Not Found', status: :not_found
  end

  attr_writer :meta_tags

  def truncate(text, options = {})
    return '' if text.blank?

    length = options[:length] || 30
    text.length > length ? "#{text[0...length]}..." : text
  end
end
