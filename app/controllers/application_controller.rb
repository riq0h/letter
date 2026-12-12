# frozen_string_literal: true

class ApplicationController < ActionController::Base
  include DisplayPrefetchBatching

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  # allow_browser versions: :modern

  # CSRFトークンは、どのリクエストでも確かめる(Mastodonと同じ)。Acceptヘッダはブラウザから
  # 自由に付けられるので、それで確認を省いてはいけない。外部から届くPOST(inboxなど)を受ける
  # コントローラは、それぞれで確認を外している。/api/ は ActionController::API で、CSRFの確認が無い
  protect_from_forgery with: :exception
  around_action :switch_locale
  around_action :reject_formats_without_template
  after_action :set_x_frame_options

  # 認証ヘルパーメソッドをビューでも使用可能にする
  helper_method :current_user, :user_signed_in?, :blog_title, :blog_footer

  private

  # 公開ページで、対象が見つからないときの応答。JSONを求められたらJSONで、それ以外の形式にはHTMLの404ページを返す
  # (Mastodonの ErrorResponses#respond_with_error と同じ応答)
  def render_page_not_found
    not_found_page = lambda do
      # 形式をHTMLに決めてから描く。JavaScript として求められたときも、レイアウト付きのページになる
      self.formats = [:html]
      render 'errors/not_found', status: :not_found, content_type: 'text/html'
    end

    respond_to do |format|
      format.html(&not_found_page)
      format.json { render json: { error: 'Not Found' }, status: :not_found }
      format.any(&not_found_page)
    end
  end

  # HTMLのテンプレートしか無いページを、ほかの形式(.json の拡張子や Accept: application/json)で求められたときは406にする。
  # テンプレートを名指しで描く所でも、名指ししないページ(RailsがUnknownFormatにする)と同じ応答になる。
  # 拾うのは、アクションが描こうとしたテンプレートそのものが無いときだけ。HTMLを描ける要求の場合と、
  # ビューの中の部分テンプレートが無い場合(ActionView::Template::Error に包まれて届く)は、不具合なのでそのまま上げる
  def reject_formats_without_template
    yield
  rescue ActionView::MissingTemplate
    raise if lookup_context.formats.include?(:html)

    raise ActionController::UnknownFormat
  end

  def activitypub_request?
    request.content_type == 'application/activity+json' ||
      request.content_type == 'application/ld+json' ||
      request.headers['Accept']&.include?('application/activity+json') ||
      request.headers['Accept']&.include?('application/ld+json')
  end

  # 現在ログイン中のユーザを取得
  def current_user
    return nil unless session[:current_user_id]

    if defined?(@current_user)
      @current_user
    else
      @current_user = WebSession.actor_for(session)
    end
  end

  # ログイン状態判定
  def user_signed_in?
    current_user.present?
  end

  # 設定の値と、未設定のときの値は InstanceConfig.get が決める(API・NodeInfo・設定画面と同じ)
  def blog_title
    InstanceConfig.get('instance_name')
  end

  def blog_footer
    InstanceConfig.get('blog_footer')
  end

  # 認証必須ページの保護
  def authenticate_user!
    return if user_signed_in?

    store_return_location
    redirect_to login_path, alert: I18n.t('auth.login_required')
  end

  # リダイレクト後の戻り先を保存
  def store_return_location
    session[:return_to] = request.fullpath if request.get? && !request.xhr?
  end

  # 画面の言語。Accept-Language のうち、使える言語でいちばん好まれるもの(Mastodonの http_accept_language と同じ)。
  # このリクエストの間だけ切り替え、同じスレッドで次に動くリクエストには残さない
  def switch_locale(&)
    I18n.with_locale(extract_locale || I18n.default_locale, &)
  end

  def extract_locale
    available = I18n.available_locales.map(&:to_s)
    accepted_languages.find { |language| available.include?(language) }
  end

  # Accept-Language の言語(主タグを小文字にしたもの)を、q値の大きい順(同じなら書かれた順)に並べる。q=0 は除く
  def accepted_languages
    entries = request.env['HTTP_ACCEPT_LANGUAGE'].to_s.split(',').each_with_index.filter_map do |entry, index|
      tag, *parameters = entry.split(';').map(&:strip)
      quality = parameters.filter_map { |parameter| parameter[/\Aq=([0-9.]+)\z/i, 1] }.first&.to_f || 1.0
      next if tag.blank? || quality <= 0

      [tag.split('-').first.downcase, -quality, index]
    end
    entries.sort_by { |_, quality, index| [quality, index] }.map(&:first).uniq
  end

  # 一貫したbase_url取得（環境変数制御下）
  def activitypub_base_url
    Rails.application.config.activitypub.base_url
  end

  def set_x_frame_options
    response.headers['X-Frame-Options'] = 'DENY'
  end
end
