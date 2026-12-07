# frozen_string_literal: true

require 'rails_helper'

# 公開のWebページの投稿カードは、返信のとき、ヘッダーと本文の間に返信先を示す1行を出す。
# 自分の投稿への返信(スレッドの続き)は返信先の本文の最初の行を添え、他のアカウントへの返信は相手のハンドルだけを出す
RSpec.describe 'Reply context on the web post cards', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:kana) { create(:actor, :remote, username: 'kana') }

  before { allow(LinkPreview).to receive(:for_display) }

  def own_post(**attrs)
    create(:activity_pub_object, actor: owner, **attrs)
  end

  def reply_to(parent, actor: owner, **attrs)
    traits = actor.local? ? [] : [:remote]
    create(:activity_pub_object, *traits, actor: actor, in_reply_to_ap_id: parent.ap_id, content: '<p>返信の本文</p>', **attrs)
  end

  # 返信先を示す行(リンクまたは文字)を、ページから取り出す
  def reply_lines
    response.parsed_body.css('.post-card-reply-context .post-card-reply-context-text')
  end

  def queries_for(path)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { get path }
    expect(response).to have_http_status(:ok)
    count
  end

  def expect_same_queries(path, add:)
    queries_for(path)
    before = queries_for(path)
    add.call

    expect(queries_for(path)).to eq(before)
  end

  describe 'a reply to the own post' do
    it 'shows the first line of a public parent and links to it' do
      parent = own_post(content: '<p>棚卸しの一日目<br>二行目は出さない</p><p>次の段落</p>')
      reply_to(parent)

      get root_path

      expect(reply_lines.map(&:text)).to eq(['続き：棚卸しの一日目…'])
      expect(reply_lines.first.name).to eq('a')
      expect(reply_lines.first['href']).to eq(post_html_path(owner.username, parent.id))
      expect(reply_lines.first['title']).to eq('返信先の投稿を開く')
    end

    it 'leaves out the fallback link of a quote at the head of the parent' do
      reply_to(own_post(content: '<p class="quote-inline">RE: <a href="https://remote.example.com/@kana/9">https://remote.example.com/@kana/9</a></p><p>引用して一言</p>'))

      get root_path

      expect(reply_lines.map(&:text)).to eq(['続き：引用して一言'])
    end

    it 'takes the first line of the text, not of the HTML source' do
      reply_to(own_post(content: "<p><a
href=\"https://shop.example/pens\" class=\"link\">万年筆の店</a>に寄った</p>"))
      reply_to(own_post(content: '<ul><li>買うもの一つ目</li><li>二つ目</li></ul>'))

      get root_path

      expect(reply_lines.map(&:text)).to contain_exactly('続き：万年筆の店に寄った', '続き：買うもの一つ目…')
    end

    it 'does not cut a long parent in the middle of a combined emoji' do
      family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}"
      reply_to(own_post(content: "<p>#{'長' * 59}#{family}まだ続く</p>"))

      get root_path

      expect(reply_lines.map(&:text)).to eq(["続き：#{'長' * 59}#{family}…"])
    end

    it 'shows a short single-line parent as it is, and cuts a long one' do
      reply_to(own_post(content: '<p>短い一行</p>', visibility: 'unlisted'))
      reply_to(own_post(content: "<p>#{'長' * 200}</p>"))

      get root_path

      expect(reply_lines.map(&:text)).to contain_exactly('続き：短い一行', "続き：#{'長' * 60}…")
    end

    it 'does not show the text of a parent that is not public' do
      parent = own_post(content: '<p>フォロワーにだけ書いたこと</p>', visibility: 'private')
      reply_to(parent)

      get root_path

      expect(reply_lines.map(&:text)).to eq(['続き'])
      expect(reply_lines.first.name).to eq('span')
      expect(response.body).not_to include('フォロワーにだけ書いたこと')
    end

    it 'does not show the text behind a content warning' do
      parent = own_post(content: '<p>結末の話</p>', summary: 'ネタバレ')
      reply_to(parent)

      get root_path

      expect(reply_lines.map(&:text)).to eq(['続き'])
      expect(reply_lines.first['href']).to eq(post_html_path(owner.username, parent.id))
    end
  end

  describe 'a reply to another account' do
    it 'shows only the author of the parent, even when the reply mentions several accounts, and never the text of the parent' do
      parent = create(:activity_pub_object, :remote, actor: kana, content: '<p>相手の投稿の本文</p>',
                                                     url: 'https://remote.example.com/@kana/1')
      taku = create(:actor, :remote, username: 'taku')
      reply = reply_to(parent)
      [kana, taku].each { |actor| Mention.create!(object: reply, actor: actor, ap_id: "#{reply.ap_id}#mention-#{actor.username}") }

      get root_path

      expect(reply_lines.map(&:text)).to eq(['@kana@remote.example.com への返信'])
      expect(reply_lines.first['href']).to eq('https://remote.example.com/@kana/1')
      expect(response.body).not_to include('相手の投稿の本文')
    end

    it 'links to the ActivityPub id of a parent that has no page URL' do
      parent = create(:activity_pub_object, :remote, actor: kana)
      reply_to(parent)

      get root_path

      expect(reply_lines.first['href']).to eq(parent.ap_id)
    end

    it 'never shows the text of a private post of another account' do
      parent = create(:activity_pub_object, :remote, actor: kana, content: '<p>限定で届いた相談</p>', visibility: 'private')
      reply_to(parent)

      get root_path

      expect(reply_lines.map(&:text)).to eq(['@kana@remote.example.com への返信'])
      expect(reply_lines.first.name).to eq('span')
      expect(response.body).not_to include('限定で届いた相談')
    end

    it 'does not make a link of a parent whose address is not http(s)' do
      reply_to(create(:activity_pub_object, :remote, actor: kana, ap_id: 'at://kana.example/app.post/1'))

      get root_path

      expect(reply_lines.map(&:text)).to eq(['@kana@remote.example.com への返信'])
      expect(reply_lines.first.name).to eq('span')
    end

    it 'shows a local account without a domain' do
      mio = create(:actor, username: 'mio', local: true)
      parent = create(:activity_pub_object, actor: mio, content: '<p>同じサーバの人の投稿</p>')
      reply_to(parent)

      get profile_path(owner.username)

      expect(reply_lines.map(&:text)).to eq(['@mio への返信'])
      expect(reply_lines.first['href']).to eq(post_html_path('mio', parent.id))
    end
  end

  describe 'a reply to a post that is not stored here' do
    it 'shows only that it is a reply and links to the parent' do
      own_post(in_reply_to_ap_id: 'https://far.example/notes/abc')

      get root_path

      expect(reply_lines.map(&:text)).to eq(['返信'])
      expect(reply_lines.first['href']).to eq('https://far.example/notes/abc')
    end

    it 'does not link to a post of this server that is gone' do
      parent = own_post
      reply_to(parent)
      parent.destroy!

      get root_path

      expect(reply_lines.map(&:text)).to eq(['返信'])
      expect(reply_lines.first.name).to eq('span')
    end

    it 'does not make a link of an address that is not http(s)' do
      own_post(in_reply_to_ap_id: 'javascript:alert(1)')

      get root_path

      expect(reply_lines.map(&:text)).to eq(['返信'])
      expect(reply_lines.first.name).to eq('span')
      expect(response.body).not_to include('javascript:alert')
    end
  end

  it 'shows no line on a post that is not a reply' do
    own_post(content: '<p>ただの投稿</p>')

    get root_path

    expect(response.body).to include('ただの投稿')
    expect(response.body).not_to include('post-card-reply-context')
  end

  it 'shows the line of a boosted reply, with the author of the boosted post as the one who continues' do
    parent = create(:activity_pub_object, :remote, actor: kana, content: '<p>連載の一回目</p>')
    Reblog.create!(actor: owner, object: reply_to(parent, actor: kana))
    other = create(:activity_pub_object, :remote, actor: create(:actor, :remote, username: 'taku'), content: '<p>質問です</p>')
    Reblog.create!(actor: owner, object: reply_to(other, actor: kana))

    get root_path

    expect(reply_lines.map(&:text)).to contain_exactly('続き：連載の一回目', '@taku@remote.example.com への返信')
    expect(response.body).not_to include('質問です')
  end

  it 'shows neither the text nor a link for a private or warned parent of a boosted reply' do
    limited = create(:activity_pub_object, :remote, actor: kana, content: '<p>限定の連載</p>', visibility: 'private')
    Reblog.create!(actor: owner, object: reply_to(limited, actor: kana))
    warned = create(:activity_pub_object, :remote, actor: kana, content: '<p>結末の話</p>', summary: 'ネタバレ',
                                                   url: 'https://remote.example.com/@kana/7')
    Reblog.create!(actor: owner, object: reply_to(warned, actor: kana))

    get root_path

    expect(reply_lines.map { |line| [line.name, line.text, line['href']] })
      .to contain_exactly(['span', '続き', nil], ['a', '続き', 'https://remote.example.com/@kana/7'])
    expect(response.body).not_to include('限定の連載')
    expect(response.body).not_to include('結末の話')
  end

  describe 'pages' do
    let!(:parent) { own_post(content: '<p>文房具の整理を始めた</p>') }
    let!(:reply) { reply_to(parent, content: '<p>付箋だけで箱が埋まる</p>') }

    it 'shows the line on the profile page' do
      get profile_path(owner.username)

      expect(reply_lines.map(&:text)).to eq(['続き：文房具の整理を始めた'])
    end

    it 'shows the line on the tag page' do
      create(:object_tag, tag: create(:tag, name: 'desk'), object: reply)

      get '/tags/desk'

      expect(reply_lines.map(&:text)).to eq(['続き：文房具の整理を始めた'])
    end

    it 'shows the line on the search page' do
      get search_index_path(q: '付箋だけで箱')

      expect(reply_lines.map(&:text)).to eq(['続き：文房具の整理を始めた'])
    end

    it 'shows the line on the main post of the page of the post' do
      get post_html_path(owner.username, reply.id)

      expect(reply_lines.map(&:text)).to eq(['続き：文房具の整理を始めた'])
      expect(reply_lines.first['href']).to eq(post_html_path(owner.username, parent.id))
    end

    it 'shows the line on the embedded post and opens the parent in another tab' do
      get embed_post_path(username: owner.username, id: reply.id)

      expect(reply_lines.map(&:text)).to eq(['続き：文房具の整理を始めた'])
      expect(reply_lines.first['target']).to eq('_blank')
    end
  end

  describe 'query count' do
    let(:thread_reply) { -> { reply_to(own_post) } }
    let(:remote_reply) { -> { reply_to(create(:activity_pub_object, :remote, actor: create(:actor, :remote))) } }
    let(:more_replies) { -> { 3.times { [thread_reply, remote_reply].each(&:call) } } }

    before { [thread_reply, remote_reply].each(&:call) }

    it 'reads the top page with the same number of queries however many replies there are' do
      expect_same_queries(root_path, add: more_replies)
      expect(reply_lines.size).to eq(8)
    end

    it 'reads the profile page with the same number of queries however many replies there are' do
      expect_same_queries(profile_path(owner.username), add: more_replies)
      expect(reply_lines.size).to eq(8)
    end

    it 'reads the boosted replies with the same number of queries however many there are' do
      boosted_reply = lambda {
        author = create(:actor, :remote)
        Reblog.create!(actor: owner, object: reply_to(create(:activity_pub_object, :remote, actor: author), actor: author))
      }
      boosted_reply.call

      expect_same_queries(root_path, add: -> { 3.times { boosted_reply.call } })
      expect(reply_lines.size).to eq(6)
    end

    it 'reads the tag page with the same number of queries however many replies there are' do
      tag = create(:tag, name: 'desk')
      tagged = -> { create(:object_tag, tag: tag, object: remote_reply.call) }
      tagged.call

      expect_same_queries('/tags/desk', add: -> { 3.times { tagged.call } })
      expect(reply_lines.size).to eq(4)
    end

    it 'reads the search page with the same number of queries however many replies there are' do
      expect_same_queries(search_index_path(q: '返信の本文'), add: more_replies)
      expect(reply_lines.size).to eq(8)
    end
  end
end
