# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusSerializationHelper do
  # テスト用のダミーコントローラでconcernをinclude
  let(:test_class) do
    Class.new do
      include StatusSerializationHelper
      include TextLinkingHelper

      # parse_content_links_onlyスタブ
      def parse_content_links_only(content)
        content
      end

      # current_userスタブ
      def current_user
        nil
      end

      def params
        {}
      end
    end
  end

  let(:helper) { test_class.new }

  describe '#parse_content_for_api_with_mentions' do
    let(:remote_actor) { create(:actor, :remote) }

    it 'does not break URLs containing mention patterns' do
      # URL内にメンションパターンを含むコンテンツ（外部サービスのプロフィールURL等）
      content = '<p>🔗 <a href="https://qbox.example.com/u/@alice@remote.example.com">https://qbox.example.com/u/@alice@remote.example.com</a></p>'
      status = create(:activity_pub_object, actor: remote_actor, content: content)

      # 不正なMentionレコードが存在する場合でもHTMLが壊れないことを検証
      mentioned_actor = create(:actor, :remote, username: 'alice', domain: 'remote.example.com')
      status.mentions.create!(actor: mentioned_actor)

      result = helper.send(:parse_content_for_api_with_mentions, status)

      # hrefが維持されること
      expect(result).to include('href="https://qbox.example.com/u/@alice@remote.example.com"')
      # ">が露出しないこと
      expect(result).not_to include('@alice">')
      # ネストした<a>タグが生成されないこと
      expect(result).not_to include('<a href="https://qbox.example.com/u/<a')
    end
  end
end
