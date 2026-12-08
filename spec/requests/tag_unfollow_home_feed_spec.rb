# frozen_string_literal: true

require 'rails_helper'

# ハッシュタグのフォローをやめたら、そのタグで入った投稿をホームから外す(Mastodonの TagUnmergeWorker と同じ)。
# フォロー中の人の投稿・自分の投稿・ほかのフォロー中のタグの投稿・ブーストは残す
RSpec.describe 'Unfollowing a hashtag', type: :request do
  let!(:owner) { create(:actor, username: 'owner', local: true) }
  let(:headers) { bearer_headers_for(owner) }
  let(:friend) { create(:actor, :remote, username: 'mika', domain: 'friend.example', ap_id: 'https://friend.example/users/mika') }
  let(:garden) { create(:tag, name: 'garden') }
  let(:balcony) { create(:tag, name: 'balcony') }

  def stranger
    create(:actor, :remote, domain: 'far.example', ap_id: "https://far.example/users/#{SecureRandom.hex(4)}")
  end

  # 投稿を作り、届いたときと同じくホームに入れる(入るかどうかは HomeFeedManager が決める)
  def arrive(actor, content, tags, deliver: true)
    traits = actor.local? ? [] : [:remote]
    post = create(:activity_pub_object, *traits, actor: actor, content: "<p>#{content}</p>", visibility: 'public')
    tags.each { |tag| ObjectTag.find_or_create_by!(tag: tag, object: post) }
    HomeFeedManager.add_status(post) if deliver
    post
  end

  def home_texts
    get '/api/v1/timelines/home', headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body.map { |status| Nokogiri::HTML5.fragment((status['reblog'] || status)['content']).text }
  end

  before do
    create(:follow, :accepted, actor: owner, target_actor: friend)
    owner.followed_tags.create!(tag: garden)
    owner.followed_tags.create!(tag: balcony)
  end

  it 'removes the posts that came in only through the tag' do
    arrive(stranger, 'tulips #garden', [garden])
    arrive(stranger, 'herbs #garden #balcony', [garden, balcony])
    arrive(friend, 'roses #garden', [garden])
    arrive(owner, 'my own #garden', [garden])
    Reblog.record_remote(actor: friend, object: arrive(stranger, 'ferns #garden', [garden], deliver: false),
                         ap_id: 'https://friend.example/boosts/1')
    expect(home_texts).to contain_exactly('tulips #garden', 'herbs #garden #balcony', 'roses #garden', 'my own #garden',
                                          'ferns #garden')

    post '/api/v1/tags/garden/unfollow', headers: headers
    expect(response).to have_http_status(:ok)

    expect(home_texts).to contain_exactly('herbs #garden #balcony', 'roses #garden', 'my own #garden', 'ferns #garden')
  end

  it 'removes the posts of the tag when no other tag is followed' do
    owner.followed_tags.where(tag: balcony).destroy_all
    arrive(stranger, 'tulips #garden', [garden])
    arrive(friend, 'roses #garden', [garden])

    post '/api/v1/tags/garden/unfollow', headers: headers

    expect(home_texts).to eq(['roses #garden'])
  end

  it 'shows the boost of a followed account that was folded into the post of the tag' do
    roses = arrive(friend, 'roses', [])
    post_of_tag = arrive(stranger, 'tulips #garden', [garden])
    Reblog.record_remote(actor: friend, object: post_of_tag, ap_id: 'https://friend.example/boosts/2')

    post '/api/v1/tags/garden/unfollow', headers: headers

    get '/api/v1/timelines/home', headers: headers
    expect(response.parsed_body.map { |status| [status.dig('account', 'acct'), status.dig('reblog', 'id') || status['id']] })
      .to eq([['mika@friend.example', post_of_tag.id.to_s], ['mika@friend.example', roses.id.to_s]])
  end
end
