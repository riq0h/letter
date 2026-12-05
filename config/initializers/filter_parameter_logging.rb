# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  # Web Pushの鍵(subscription[keys][auth]・[p256dh])と、OAuthの認可コード(code)。
  # 上の部分一致には掛からないので、名前の完全一致で隠す
  /\A(auth|p256dh|code)\z/
]
