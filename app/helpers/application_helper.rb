# frozen_string_literal: true

module ApplicationHelper
  include StatusSerializer

  # 外部URLのプロトコルを検証し、http(s)以外は '#' を返す
  def safe_external_url(url)
    return '#' if url.blank?

    uri = URI.parse(url.to_s)
    %w[http https].include?(uri.scheme) ? url : '#'
  rescue URI::InvalidURIError
    '#'
  end

  # 背景色。未設定のときの色は InstanceConfig が決める(設定画面に出す値と同じ)
  def background_color
    InstanceConfig.get('background_color')
  end

  def embed_code(post)
    embed_url = embed_post_url(username: post.actor.username, id: post.id)
    post_url = post_html_url(username: post.actor.username, id: post.id)
    script_url = "#{root_url}embed.js"

    <<~HTML.strip
      <div class="letter-embed" data-embed-url="#{embed_url}">
        <a href="#{post_url}">@#{post.actor.username}の投稿を見る</a>
      </div>
      <script async src="#{script_url}"></script>
    HTML
  end
end
