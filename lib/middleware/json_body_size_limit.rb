# frozen_string_literal: true

# JSONの本文が大きすぎるリクエストを、アプリに渡す前に413で断るRackミドルウェア。
# Content-TypeがJSONのリクエストは、Railsが認証やinboxの大きさの確認より前に本文を全部読んで
# 解析する(存在しないURLあてでも)。Content-Lengthを先に見て、読む前に断る
# (Mastodonのinboxの skip_large_payload と同じ考え方。上限はinboxの1MBの2倍)。
# ファイルのアップロード(multipart)は対象にしない
class JsonBodySizeLimit
  MAX_BODY_SIZE = 2 * 1024 * 1024
  # application/json・application/activity+json・application/ld+json など
  JSON_MEDIA_TYPE = /\A(?:application\/(?:[\w.-]+\+)?json|application\/jsonrequest|text\/x-json)\z/
  RESPONSE_BODY = '{"error":"Request entity too large"}'

  def initialize(app)
    @app = app
  end

  def call(env)
    return too_large if json?(env['CONTENT_TYPE']) && env['CONTENT_LENGTH'].to_i > MAX_BODY_SIZE

    @app.call(env)
  end

  private

  # Content-Typeの媒体型は、Railsと同じく最初の「,」「;」の手前までを見る
  # (ActionDispatch::Http::MimeNegotiation#content_mime_type)。切り方が違うと、Railsだけが
  # JSONとして解析する書き方が残る
  def json?(content_type)
    JSON_MEDIA_TYPE.match?(content_type.to_s[/\A[^,;]*/].to_s.strip.downcase)
  end

  def too_large
    [413, { 'content-type' => 'application/json; charset=utf-8', 'content-length' => RESPONSE_BODY.bytesize.to_s }, [RESPONSE_BODY]]
  end
end
