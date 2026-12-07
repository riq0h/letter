# frozen_string_literal: true

# 他サーバのWebFingerの応答を差し替える。
#   stub_webfinger('mika@far.example' => 'https://far.example/users/mika',
#                  'mika@social.far.example' => { subject: 'acct:mika@far.example', href: 'https://social.far.example/users/mika' })
# 値がURLなら、引かれたハンドルをそのまま名乗って(subject)、そのURLのアクターを指す応答になる。
# 書いていないハンドルには 404 を返す。引かれたハンドルは webfinger_requests に残る
module WebfingerAnswers
  def stub_webfinger(answers = {})
    @webfinger_requests = []
    allow(Resolv).to receive(:getaddresses).and_return(['93.184.216.34'])
    allow(OutboundHttp).to receive(:get) do |url, **|
      acct = requested_acct(url)
      @webfinger_requests << acct if acct
      answer = answers[acct]
      answer ? webfinger_response(acct, answer) : OutboundHttp::Response.new(code: 404, body: '')
    end
  end

  def webfinger_requests
    @webfinger_requests || []
  end

  private

  # そのハンドルのドメインのサーバに宛てたWebFingerの問い合わせなら、引かれたハンドル(user@domain)
  def requested_acct(url)
    uri = URI.parse(url)
    return nil unless uri.path == '/.well-known/webfinger'

    acct = URI.decode_www_form(uri.query.to_s).to_h['resource'].to_s.delete_prefix('acct:')
    acct if acct.end_with?("@#{uri.host}")
  end

  def webfinger_response(acct, answer)
    answer = { href: answer } if answer.is_a?(String)
    body = { 'links' => [{ 'rel' => 'self', 'type' => 'application/activity+json', 'href' => answer.fetch(:href) }] }
    subject = answer.fetch(:subject, "acct:#{acct}")
    body['subject'] = subject if subject
    OutboundHttp::Response.new(code: 200, body: body.to_json)
  end
end

RSpec.configure do |config|
  config.include WebfingerAnswers
end
