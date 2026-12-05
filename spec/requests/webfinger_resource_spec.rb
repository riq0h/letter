# frozen_string_literal: true

require 'rails_helper'

# WebFinger(/.well-known/webfinger)。Mastodonと同じく、ユーザ名とドメインの大文字小文字を区別せず、
# aliasesとprofile-pageにはWebのプロフィールのページ(/@ユーザ名)を載せる
RSpec.describe 'WebFinger', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:base_url) { Rails.application.config.activitypub.base_url }
  let(:domain) { Rails.application.config.activitypub.domain }

  def webfinger(resource)
    get '/.well-known/webfinger', params: { resource: resource }
  end

  # jrd+json の応答は parsed_body では読まれないので、明示的に読む
  def body
    JSON.parse(response.body) # rubocop:disable Rails/ResponseParsedBody
  end

  def link(rel)
    body['links'].find { |item| item['rel'] == rel }
  end

  it 'lists the profile page and the account URL as aliases, and the profile page as profile-page' do
    webfinger("acct:#{owner.username}@#{domain}")

    expect(response).to have_http_status(:ok)
    expect(body['subject']).to eq("acct:owner@#{domain}")
    expect(body['aliases']).to eq(["#{base_url}/@owner", "#{base_url}/users/owner"])
    expect(link('http://webfinger.net/rel/profile-page')['href']).to eq("#{base_url}/@owner")
    expect(link('self')['href']).to eq("#{base_url}/users/owner")
  end

  it 'finds the account whatever the case of the user name and the domain' do
    owner
    webfinger("acct:OWNER@#{domain.upcase}")

    expect(response).to have_http_status(:ok)
    expect(body['subject']).to eq("acct:owner@#{domain}")
  end

  it 'finds the account without the acct: prefix' do
    webfinger("#{owner.username}@#{domain}")

    expect(response).to have_http_status(:ok)
  end

  it 'finds the account from the URL of its profile page or its ActivityPub id' do
    owner
    ["#{base_url}/@owner", "#{base_url}/users/owner", "#{base_url}/users/Owner"].each do |url|
      webfinger(url)

      expect(response).to have_http_status(:ok), url
      expect(body['subject']).to eq("acct:owner@#{domain}")
    end
  end

  it 'answers 404 for a URL that cannot be read, instead of failing' do
    webfinger('http://a b')

    expect(response).to have_http_status(:not_found)
  end

  it 'does not offer a remote follow page, which this server does not have' do
    webfinger("acct:#{owner.username}@#{domain}")

    expect(link('http://ostatus.org/schema/1.0/subscribe')).to be_nil
  end

  it 'gives the default avatar as a PNG image' do
    webfinger("acct:#{owner.username}@#{domain}")

    expect(link('http://webfinger.net/rel/avatar')).to include('type' => 'image/png')
  end

  it 'gives the type of the stored avatar' do
    owner.avatar.attach(io: StringIO.new('jpeg'), filename: 'avatar.jpg', content_type: 'image/jpeg', identify: false)

    webfinger("acct:#{owner.username}@#{domain}")

    expect(link('http://webfinger.net/rel/avatar')).to include('type' => 'image/jpeg')
  end
end
