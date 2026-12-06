# frozen_string_literal: true

require 'rails_helper'

# プロフィールのページ: 凍結されたアカウントと、続きのページでの固定した投稿
RSpec.describe 'Profile page', type: :request do
  let(:owner) { create(:actor, username: 'owner', local: true) }

  it 'answers 403 for a suspended account' do
    owner.update!(suspended: true)

    get "/@#{owner.username}"

    expect(response).to have_http_status(:forbidden)
  end

  it 'fills a following page with posts even when old posts are pinned' do
    posts = Array.new(ProfilesController::PAGE_SIZE + 4) do |index|
      post = create(:activity_pub_object, :note, actor: owner, local: true, visibility: 'public',
                                                 content: "numbered post #{index}!")
      post.tap { |created| created.update_column(:published_at, (index + 1).minutes.ago) }
    end
    posts.last(3).each { |post| PinnedStatus.create!(actor: owner, object: post) }

    get "/@#{owner.username}", params: { max_id: "post_#{posts.first.id}" }

    expect(response).to have_http_status(:ok)
    expect(response.body.scan(/numbered post \d+!/).uniq.size).to eq(ProfilesController::PAGE_SIZE)
  end
end
