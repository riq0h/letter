# frozen_string_literal: true

module StatusEditHandler
  extend ActiveSupport::Concern
  include MediaSerializer

  # 編集履歴用の一時オブジェクト構造体
  TempEditStatus = Struct.new(:content, :summary, :mentions, :tags, :id)
  TempActor = Struct.new(:id, :username, :local?)
  TempMention = Struct.new(:actor, :acct)
  TempTag = Struct.new(:name)

  private

  def build_edit_params
    # Mastodon API poll format: poll[options][] または poll: { options: [] }
    edit_params = params.permit(:status, :spoiler_text, :language, :sensitive, :quote_approval_policy,
                                media_ids: [], media_attributes: %i[id description focus],
                                poll: [:expires_in, :multiple, :hide_totals, { options: [] }])

    # spoiler_textをsummaryにマッピング（ActivityPubObjectで使用されるフィールド名）
    edit_params[:summary] = edit_params.delete(:spoiler_text) if edit_params.key?(:spoiler_text)

    # 言語は、言語のタグに見えるときだけ変える。使えなければ今の言語のまま(Mastodonと同じ)
    edit_params[:language] = ActivityPubLanguage.from_client(edit_params[:language]) if edit_params.key?(:language)

    if edit_params.key?(:quote_approval_policy)
      edit_params[:quote_policy] = QuotePolicy.setting_for(@status.visibility, edit_params.delete(:quote_approval_policy))
    end

    # contentパラメータをstatusからマッピング
    edit_params[:content] = edit_params.delete(:status) if edit_params.key?(:status)

    # メディアIDの処理（パラメータが存在しない場合は空配列として扱う）
    edit_params[:media_ids] = if edit_params.key?(:media_ids) && edit_params[:media_ids].is_a?(Array)
                                edit_params[:media_ids].compact.compact_blank
                              else
                                []
                              end

    # 投票パラメータの処理(Mastodonと同じく、送られなかったときは投票を外す)
    edit_params[:poll] = edit_poll_params(edit_params.delete(:poll))

    edit_params
  end

  def edit_poll_params(poll)
    return nil if poll.blank? || poll[:options].blank?

    boolean = ActiveModel::Type::Boolean.new
    {
      options: poll[:options].compact.compact_blank,
      multiple: boolean.cast(poll[:multiple]) || false,
      hide_totals: boolean.cast(poll[:hide_totals]) || false,
      expires_in: poll[:expires_in]
    }
  end

  def process_mentions_and_tags_for_edit(edit_params)
    return unless edit_params[:content]

    content = edit_params[:content]
    parsed_content = Content.new_from_text(content)

    # メンションの処理
    if parsed_content.mentions?
      # parsed_content.mentionsはハッシュの配列なのでpluckは使用できない
      mentions = parsed_content.mentions.map { |m| m[:username] }.uniq # rubocop:disable Rails/Pluck
      edit_params[:mentions] = mentions
    end

    # ハッシュタグの処理
    edit_params[:tags] = parsed_content.hashtags if parsed_content.hashtags?
  end

  def build_current_version
    {
      account: serialized_account(@status.actor),
      content: StrictHtmlSanitizer.sanitize(@status.content),
      created_at: (@status.edited_at || @status.published_at).iso8601,
      emojis: extract_emojis_from_status(@status),
      media_attachments: @status.ordered_media_attachments.filter_map { |media| serialize_single_media_attachment(media) },
      poll: serialize_poll(@status),
      sensitive: @status.sensitive || false,
      spoiler_text: @status.summary || '',
      tags: @status.tags.map { |tag| serialize_tag(tag) },
      mentions: @status.mentions.includes(:actor).map { |mention| serialize_mention(mention) }
    }
  end

  def build_edit_version(edit)
    # 編集時のコンテンツから動的に情報を抽出
    temp_status = build_temp_status_for_edit(edit)

    {
      account: serialized_account(@status.actor),
      content: StrictHtmlSanitizer.sanitize(edit.content),
      created_at: edit.created_at.iso8601,
      emojis: serialized_emojis(temp_status),
      media_attachments: serialized_edit_media(edit),
      poll: build_poll_from_edit_options(edit),
      sensitive: edit.sensitive || false,
      spoiler_text: edit.summary || '',
      tags: serialized_tags(temp_status),
      mentions: serialized_mentions(temp_status)
    }
  end

  # 編集履歴の添付。代替テキストはその時点のものを返す
  def serialized_edit_media(edit)
    edit.media_with_descriptions.filter_map do |media, description|
      serialize_single_media_attachment(media)&.merge(description: description.to_s)
    end
  end

  def serialized_media_attachment_from_data(media_data)
    {
      id: media_data['id'],
      type: media_data['type'],
      url: media_data['url'],
      preview_url: media_data['preview_url'],
      description: media_data['description'],
      meta: media_data['meta'] || {}
    }
  end

  def serialized_poll_from_data(poll_data)
    {
      id: poll_data['id'],
      expires_at: poll_data['expires_at'],
      expired: poll_data['expired'] || false,
      multiple: poll_data['multiple'] || false,
      votes_count: poll_data['votes_count'] || 0,
      options: poll_data['options'] || [],
      voted: poll_data['voted'] || false,
      own_votes: poll_data['own_votes'] || []
    }
  end

  def serialized_tag_from_data(tag_data)
    {
      name: tag_data['name'],
      url: tag_data['url']
    }
  end

  def serialized_mention_from_data(mention_data)
    {
      id: mention_data['id'],
      username: mention_data['username'],
      acct: mention_data['acct'],
      url: mention_data['url']
    }
  end

  def extract_emojis_from_status(status)
    # コンテンツと概要からカスタム絵文字を抽出
    text_content = [status.content, status.summary].compact.join(' ')
    emojis = EmojiPresenter.extract_emojis_from(text_content)
    emojis.map(&:to_activitypub)
  rescue StandardError
    []
  end

  # 編集履歴用：既存のシリアライザメソッドを活用するための一時オブジェクト作成
  def build_temp_status_for_edit(edit)
    # コンテンツからメンション・タグを動的に抽出
    mentions_objs = []
    tags_objs = []

    if edit.content.present?
      parsed_content = Content.new_from_text(edit.content)

      # メンション用の簡易オブジェクト作成
      mentions_objs = parsed_content.mentions.map do |mention_data|
        TempMention.new(
          TempActor.new(
            0,
            mention_data[:username],
            mention_data[:domain].nil?
          ),
          mention_data[:acct]
        )
      end

      # タグ用の簡易オブジェクト作成
      tags_objs = parsed_content.hashtags.map { |tag_name| TempTag.new(tag_name) }
    end

    # 既存のserializedメソッドと互換性のある構造を作成
    TempEditStatus.new(
      edit.content,
      edit.summary,
      mentions_objs,
      tags_objs,
      edit.id
    )
  end

  def build_poll_from_edit_options(edit)
    return nil if edit.poll_options.blank? || edit.poll_options.empty?

    {
      id: '0',
      expires_at: nil,
      expired: false,
      multiple: false,
      votes_count: 0,
      voters_count: 0,
      options: edit.poll_options.map { |option| { title: option, votes_count: 0 } },
      emojis: [],
      voted: false,
      own_votes: []
    }
  rescue StandardError
    nil
  end
end
