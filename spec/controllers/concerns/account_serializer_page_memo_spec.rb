# frozen_string_literal: true

require 'rails_helper'

# 先読みしたページでは、同じアカウントを1回だけ組み立てて使い回す
RSpec.describe AccountSerializer do
  let(:viewer) { create(:actor) }
  let(:harness) do
    user = viewer
    Class.new do
      include StatusSerializationHelper

      define_method(:current_user) { user }
      def params = {}
    end.new
  end
  let(:author) do
    create(:actor, :remote, domain: 'author.example', display_name: 'author', note: '<p>hello</p>',
                            fields: [{ name: 'site', value: 'https://author.example/' }].to_json)
  end

  def load_page(*statuses)
    page = ActivityPubObject.includes(Streaming::Renderer::STATUS_INCLUDES).find(statuses.map(&:id))
    harness.send(:preload_all_status_data, page)
    page
  end

  it 'builds the account of an author once for a page of their posts' do
    statuses = Array.new(3) { create(:activity_pub_object, :remote, actor: author) }
    page = load_page(*statuses)
    allow(harness).to receive(:account_fields).and_call_original

    accounts = page.map { |status| harness.send(:serialized_status, status)[:account] }

    expect(harness).to have_received(:account_fields).once
    expect(accounts.pluck(:id)).to all(eq(author.id.to_s))
    expect(accounts.pluck(:note)).to all(eq('<p>hello</p>'))
  end

  it 'gives each caller its own copy' do
    page = load_page(create(:activity_pub_object, :remote, actor: author))

    first = harness.send(:serialized_account, page.first.actor)
    first[:mute_expires_at] = 'changed'

    expect(harness.send(:serialized_account, page.first.actor)).not_to have_key(:mute_expires_at)
  end

  it 'builds the account again after the preloaded data is cleared' do
    status = create(:activity_pub_object, :remote, actor: author)
    harness.send(:serialized_status, load_page(status).first)
    author.update!(display_name: 'renamed')

    harness.send(:clear_preloaded_status_data)
    account = harness.send(:serialized_status, load_page(status).first)[:account]

    expect(account[:display_name]).to eq('renamed')
  end

  it 'does not reuse accounts where nothing was preloaded' do
    allow(harness).to receive(:account_fields).and_call_original

    2.times { harness.send(:serialized_account, author) }

    expect(harness).to have_received(:account_fields).twice
  end
end
