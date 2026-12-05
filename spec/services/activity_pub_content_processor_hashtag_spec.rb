# frozen_string_literal: true

require 'rails_helper'

# 投稿に付けるハッシュタグと、本文のハッシュタグのリンクは、同じ規則(Tag::HASHTAG_RE)で決まる
RSpec.describe ActivityPubContentProcessor do
  let(:local_actor) { create(:actor, local: true) }
  let(:remote_actor) { create(:actor, :remote) }

  def local_post(text)
    create(:activity_pub_object, actor: local_actor, content: text)
  end

  def remote_post(html)
    create(:activity_pub_object, :remote, actor: remote_actor, content: html)
  end

  def tag_names(object)
    object.reload.tags.pluck(:name)
  end

  # 本文のハッシュタグのリンク(このサーバのタグを指すもの)が指すタグの名前
  def linked_tag_names(object)
    tags_url = "#{Rails.application.config.activitypub.base_url}/tags/"
    links = Nokogiri::HTML5.fragment(object.reload.content).css('a.hashtag')
    links.filter_map { |link| CGI.unescape(link['href'].delete_prefix(tags_url)) if link['href'].start_with?(tags_url) }
  end

  describe 'hashtags in a local post' do
    it 'does not take URL fragments or a # inside a word' do
      object = local_post('手順は https://example.com/page#section にある。issue#12 と C#で書いた')

      expect(tag_names(object)).to be_empty
    end

    it 'requires a letter in the name' do
      object = local_post('#123 #123abc #abc123')

      expect(tag_names(object)).to contain_exactly('123abc', 'abc123')
    end

    it 'ends the name at Japanese punctuation' do
      expect(tag_names(local_post('#ラーメン。うまい'))).to eq(['ラーメン'])
    end

    it 'ends the name and the link at the full-width space' do
      object = local_post("#タグ\u3000本文")

      expect(tag_names(object)).to eq(['タグ'])
      expect(object.content).to include(">#<span>タグ</span></a>\u3000本文")
    end

    it 'takes and links a hashtag written with the full-width sign' do
      object = local_post('＃全角')

      expect(tag_names(object)).to eq(['全角'])
      expect(linked_tag_names(object)).to eq(['全角'])
    end

    it 'keeps a hyphen inside the name only' do
      object = local_post('#foo-bar と #foo-')

      expect(tag_names(object)).to contain_exactly('foo-bar', 'foo')
    end

    it 'does not take or link a # glued to a URL or a mention' do
      object = local_post('https://x.example/#tag と @alice@host.example#tag と #ok')

      expect(tag_names(object)).to eq(['ok'])
      expect(linked_tag_names(object)).to eq(['ok'])
    end

    [
      "It's #ruby and #Rails",
      "#タグ\u3000本文",
      "本文\u3000#タグ",
      '＃全角 と #ラーメン。うまい',
      'https://example.com/page#section issue#12 C#で #123 #123abc',
      "#foo-bar と #foo-\n#行頭",
      '#rubyhttps://example.com/'
    ].each do |text|
      it "links exactly the hashtags it attaches: #{text.inspect}" do
        object = local_post(text)

        expect(linked_tag_names(object)).to match_array(tag_names(object))
      end
    end
  end

  describe 'hashtags in the HTML of a remote post' do
    it 'finds a hashtag at the start of a paragraph' do
      object = remote_post('<p>line</p><p>#ruby</p>')

      expect(tag_names(object)).to eq(['ruby'])
      expect(linked_tag_names(object)).to eq(['ruby'])
    end

    it 'does not join a hashtag at the end of a paragraph or a line to the next one' do
      object = remote_post('<p>#ruby</p><p>next</p><p>#rails<br>next line</p>')

      expect(tag_names(object)).to contain_exactly('ruby', 'rails')
    end

    it 'does not take or link a # glued to the end of a link or to a word before inline markup' do
      object = remote_post('<p><a href="https://x.example/">x.example</a>#tag foo<b>#bar</b> x <b>#baz</b></p>')

      expect(tag_names(object)).to eq(['baz'])
      expect(linked_tag_names(object)).to eq(['baz'])
    end

    it 'reads the hashtags that Mastodon has linked' do
      object = remote_post(
        '<p>line</p><p><a href="https://mastodon.example/tags/ruby" class="mention hashtag" rel="tag">#<span>Ruby</span></a> ' \
        '<a href="https://mastodon.example/tags/rails" class="mention hashtag" rel="tag">#<span>rails</span></a></p>'
      )

      expect(tag_names(object)).to contain_exactly('ruby', 'rails')
    end

    it 'does not take an entity, numbers only or the fragment of a link that Mastodon has split' do
      object = remote_post(
        '<p>It&#39;s #ruby, #123 and <a href="https://example.com/a-long-path/page#section" rel="nofollow noopener" ' \
        'target="_blank"><span class="invisible">https://</span><span class="ellipsis">example.com/a-long-path/page</span>' \
        '<span class="invisible">#section</span></a></p>'
      )

      expect(tag_names(object)).to eq(['ruby'])
    end
  end
end
