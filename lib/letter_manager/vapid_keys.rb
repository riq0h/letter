# frozen_string_literal: true

require 'base64'
require 'openssl'

module LetterManager
  # Web Push の VAPID の鍵。サーバ(WebPushDelivery・VapidKeyHelper)が読む形式、つまり PEM を Base64 にした
  # 1行で扱う。Rails を読み込まずに使える(管理ツールの本体と rails webpush:generate_vapid_key が使う)
  module VapidKeys
    NAMES = %w[VAPID_PUBLIC_KEY VAPID_PRIVATE_KEY].freeze

    module_function

    # P-256 の鍵の組を作る。.env に書く名前と値のハッシュを返す
    def generate
      key = OpenSSL::PKey::EC.generate('prime256v1')
      {
        'VAPID_PUBLIC_KEY' => Base64.strict_encode64(key.public_to_pem),
        'VAPID_PRIVATE_KEY' => Base64.strict_encode64(key.to_pem)
      }
    end

    # .env の内容の VAPID の行を、渡された鍵に置き換える(ほかの行はそのまま。鍵の行は末尾に書く)
    def replace_in_env(content, keys)
      kept = content.lines.reject { |line| NAMES.any? { |name| line.start_with?("#{name}=") } }.join.rstrip
      kept = "#{kept}\n" unless kept.empty?
      kept + NAMES.map { |name| "#{name}=#{keys.fetch(name)}\n" }.join
    end

    # 鍵の組がサーバで使えるかを確かめる。使えれば nil、使えなければ理由(:missing・:unreadable・:not_private・
    # :mismatch)を返す
    def problem(public_key, private_key)
      return :missing if public_key.to_s.empty? || private_key.to_s.empty?

      private_ec = OpenSSL::PKey::EC.new(Base64.decode64(private_key))
      public_ec = OpenSSL::PKey::EC.new(Base64.decode64(public_key))
      return :not_private unless private_ec.private?
      return :mismatch unless public_ec.public_key == private_ec.public_key

      nil
    rescue OpenSSL::PKey::PKeyError, ArgumentError
      :unreadable
    end
  end
end
