# frozen_string_literal: true

require 'rails_helper'

# タグの日ごとの利用(history)は、認証の要らないタグのAPIに出る。公開の投稿だけで数え、
# フォロワー限定・DM・未収載の投稿でタグを使ったことが外から分からないようにする(Mastodonと同じ)
RSpec.describe 'History of a hashtag', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }
  let(:tag) { create(:tag, name: 'garden') }

  def use_tag(actor, visibility)
    create(:object_tag, tag: tag, object: create(:activity_pub_object, actor: actor, visibility: visibility))
  end

  def today
    get "/api/v1/tags/#{tag.name}"
    expect(response).to have_http_status(:ok)
    response.parsed_body['history'].first
  end

  it 'counts only the public posts of today' do
    friend = create(:actor, :remote)
    use_tag(owner, 'public')
    use_tag(friend, 'public')
    use_tag(owner, 'direct')
    use_tag(owner, 'private')
    use_tag(create(:actor, :remote), 'unlisted')
    use_tag(create(:actor, :remote), 'direct')

    expect(today).to include('uses' => '2', 'accounts' => '2')
  end

  it 'shows no use for a tag used only in posts that are not public' do
    use_tag(owner, 'direct')
    use_tag(owner, 'private')

    expect(today).to include('uses' => '0', 'accounts' => '0')
  end
end
