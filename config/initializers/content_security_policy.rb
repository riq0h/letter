# frozen_string_literal: true

# Content-Security-Policy。Mastodon(config/initializers/content_security_policy.rb)と同じ形で、
# 既定で何も許さず、必要な取得元だけを許す。
#
# Mastodonと違うところ:
# - img-src・media-src は https: 全体を許す。他サーバのアバター・添付・絵文字・リンクのプレビュー画像を、
#   取り込む前は相手のURLのまま表示するため(Mastodonは必ず自サーバに取り込んでから表示する)
# - style-src は 'unsafe-inline' を許す。ビューと絵文字の画像が style 属性を使うため
# - font-src・style-src は Webフォントの配信元(fonts.bunny.net)を許す
# - script-src のnonceは、importmap(<script type="importmap">)と、Turboを読み込まないレイアウト
#   (OAuthの画面・埋め込み)のスクリプトに付ける。Turboで切り替わるページには、nonceが要る
#   インラインのスクリプトを置かない(切り替え後のページのnonceは、最初に読み込んだページの
#   ポリシーと一致しない)。動作は app/javascript に置く
web_font_host = 'https://fonts.bunny.net'

Rails.application.config.content_security_policy do |p|
  p.base_uri        :none
  p.default_src     :none
  p.frame_ancestors :none
  p.font_src        :self, web_font_host
  p.img_src         :self, :data, :blob, :https
  p.media_src       :self, :data, :blob, :https
  p.manifest_src    :self
  p.form_action     :self
  p.child_src       :self
  p.worker_src      :self
  p.connect_src     :self
  p.script_src      :self
  p.frame_src       :self
  p.style_src       :self, :unsafe_inline, web_font_host
end

Rails.application.config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
Rails.application.config.content_security_policy_nonce_directives = %w[script-src]

# CSP_REPORT_ONLY=true で、止めずにブラウザのコンソールへ違反を出すだけにする(表示が崩れたときの切り分け用)
Rails.application.config.content_security_policy_report_only = ENV['CSP_REPORT_ONLY'] == 'true'

Rails.application.config.to_prepare do
  # 許可・拒否のフォームは、送信の後にアプリのredirect_uri(他のサイトやアプリ独自のスキーム)へ転送される。
  # form-action はその転送にも効くので、この画面では指定しない(MastodonのOAuth::AuthorizationsControllerと同じ)
  Doorkeeper::AuthorizationsController.content_security_policy { |p| p.form_action(false) }
end
