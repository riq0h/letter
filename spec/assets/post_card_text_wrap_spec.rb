# frozen_string_literal: true

require 'spec_helper'

# 共通の投稿カード(2ページ目以降・プロフィール)の本文は、空白の無い長いURLも枠の中で折り返す。
# 折り返しの指定が無い(無効な値は宣言ごと無視される)と、スマホの幅で本文が枠と画面からはみ出す
RSpec.describe 'app/assets/stylesheets/application.css' do # rubocop:disable RSpec/DescribeClass
  let(:css) { File.read(File.expand_path('../../app/assets/stylesheets/application.css', __dir__)) }

  def declarations(selector)
    block = css[/^#{Regexp.escape(selector)}\s*\{([^}]*)\}/, 1].to_s
    block.scan(/([a-z-]+)\s*:\s*([^;]+);/).to_h { |name, value| [name, value.delete_suffix('!important').strip] }
  end

  it 'wraps long words in the text of the shared post card' do
    expect(declarations('.post-card-content-text')).to include('white-space' => 'pre-wrap', 'overflow-wrap' => 'anywhere')
  end

  it 'uses only values of word-break that browsers understand' do
    values = css.scan(/word-break\s*:\s*([^;!]+)/).flatten.map(&:strip)

    expect(values - %w[normal break-all keep-all break-word auto-phrase]).to be_empty
  end
end
