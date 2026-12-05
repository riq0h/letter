# frozen_string_literal: true

require 'rails_helper'

# 投稿の文書の@contextは、文書で使う語をすべて定義する。JSON-LDとして読む実装は、定義の無い語を捨てる
RSpec.describe ActivityPubObjectSerializer do
  let(:author) { create(:actor) }
  let(:definitions) { described_class::POST_CONTEXT.grep(Hash).reduce({}, :merge) }

  # AS2の語彙にある語。これ以外は@contextで定義されていなければならない
  let(:as2_terms) do
    %w[
      id type actor attributedTo to cc content contentMap context name summary published updated url tag attachment
      inReplyTo replies likes shares icon mediaType href width height oneOf anyOf closed endTime totalItems
      items first next partOf object source
    ]
  end

  # contentMap のキーは語ではなく、言語のタグ
  def keys_in(value)
    case value
    when Hash then value.except('@context').flat_map { |key, child| [key] + (key == 'contentMap' ? [] : keys_in(child)) }
    when Array then value.flat_map { |child| keys_in(child) }
    else []
    end
  end

  it 'puts the ActivityStreams context first and one dictionary of terms after it' do
    expect(described_class::POST_CONTEXT.first).to eq('https://www.w3.org/ns/activitystreams')
    expect(described_class::POST_CONTEXT.size).to eq(2)
  end

  it 'defines the terms Mastodon defines for posts' do
    expect(definitions).to include(
      'sensitive' => 'as:sensitive', 'Hashtag' => 'as:Hashtag', 'Emoji' => 'toot:Emoji',
      'blurhash' => 'toot:blurhash', 'votersCount' => 'toot:votersCount',
      'focalPoint' => { '@container' => '@list', '@id' => 'toot:focalPoint' },
      'atomUri' => 'ostatus:atomUri', 'conversation' => 'ostatus:conversation'
    )
  end

  it 'defines quoteUrl as Misskey and Fedify do, and _misskey_quote as an IRI' do
    expect(definitions['quoteUrl']).to eq('as:quoteUrl')
    expect(definitions['_misskey_quote']).to eq('https://misskey-hub.net/ns#_misskey_quote')
    expect(Rails.application.config.activitypub.context_url.grep(Hash).first['_misskey_quote'])
      .to eq('https://misskey-hub.net/ns#_misskey_quote')
  end

  it 'defines every term a post with a content warning, a poll and a quote uses' do
    quoted = create(:activity_pub_object, :note, actor: create(:actor, :remote))
    status = create(:activity_pub_object, actor: author, local: true, object_type: 'Question', visibility: 'public',
                                          summary: 'Spoiler', sensitive: true, content: 'Which one? #ruby')
    create(:poll, object: status)
    create(:quote_post, object: status, quoted_object: quoted, actor: author)

    json = described_class.new(status.reload).to_activitypub
    defined_in_document = json['@context'].grep(Hash).reduce({}, :merge).keys

    expect(keys_in(json).uniq - as2_terms - defined_in_document).to eq([])
  end

  it 'uses the same context for the Create that carries the post' do
    status = create(:activity_pub_object, :note, actor: author, local: true)
    activity = Activity.create!(ap_id: "#{status.ap_id}/activity", activity_type: 'Create', actor: author,
                                object: status, published_at: Time.current, local: true)

    expect(ActivityBuilders::CreateActivityBuilder.new(activity).build['@context']).to eq(described_class::POST_CONTEXT)
  end
end
