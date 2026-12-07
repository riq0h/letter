# frozen_string_literal: true

# 他サーバのページの「フォロー」「ブースト」などから来た人を、その投稿・アカウントを開いた状態のクライアントへ送る
# (Mastodonの /authorize_interaction と同じ口。WebFingerの subscribe と FEP-3b86 の Object のテンプレートが、ここを指す)。
# このサーバには投稿や操作のWebの画面が無いので、設定したクライアント(Phanpy)に開かせる
class AuthorizeInteractionsController < ApplicationController
  # GET /authorize_interaction?uri=<URL か user@domain>(Mastodonと同じく、uri が無ければ acct も読む)
  # 転送先は、設定したクライアントのURLの # より後ろに、開くもの(Phanpyの経路)を付けたもの。
  # 渡された値は # より後ろに入るだけなので、転送先のホストは uri の中身では変わらない。
  # 投稿やアカウントを読まず、他サーバへ取りに行かず、何も変えないので、ログインは求めない
  # (操作するときの認証はクライアントが持つ)
  def show
    route = client_route
    return render 'errors/not_found', status: :not_found, formats: [:html] unless route

    redirect_to "#{InstanceConfig.interaction_client_url}/#/#{route}", allow_other_host: true
  end

  private

  def client_route
    raw = params[:uri].presence || params[:acct]
    return nil unless raw.is_a?(String) && raw.present?

    url_route(raw) || account_route(raw)
  end

  # http(s)でホストのあるURL。正規化して(ASCIIだけにして)、# 以降は落とす。
  # PhanpyはURLをそのまま経路にすると、そのURLを開く(src/pages/http-route.jsx)。
  # ただし経路の ? 以降はURLとして扱わないので、? を含むURLは検索の画面で引かせる(src/pages/search.jsx)
  def url_route(raw)
    uri = Addressable::URI.parse(raw.strip).normalize
    return nil unless %w[http https].include?(uri.scheme) && uri.host.present?

    uri.fragment = nil
    target = uri.to_s
    return nil unless target.match?(/\A[\x21-\x7e]+\z/)

    uri.query.nil? ? target : search_route(target)
  rescue Addressable::URI::InvalidURIError
    nil
  end

  # user@domain の表記(先頭の @ や acct: は付いていてもよい)は、Phanpyのアカウントの検索で引かせる
  def account_route(raw)
    handle = AccountIdentifier.parse_handle(raw)
    return nil unless handle

    search_route("@#{handle}", type: 'accounts')
  end

  def search_route(query, type: nil)
    route = "search?q=#{ERB::Util.url_encode(query)}"
    type ? "#{route}&type=#{type}" : route
  end
end
