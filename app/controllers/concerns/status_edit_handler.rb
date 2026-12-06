# frozen_string_literal: true

module StatusEditHandler
  extend ActiveSupport::Concern
  include MediaSerializer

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

  # 編集履歴の版は、Mastodonの StatusEdit と同じ項目にする(tags・mentions は無い)。
  # カスタム絵文字は、その版の本文とCWに書かれたものを、投稿と同じ規則で探す(投稿者のサーバのもの、
  # 無ければこのサーバ、ほかのサーバの順。Mastodonの StatusEdit#emojis は投稿者のサーバのものだけを探す)
  def build_current_version
    {
      account: serialized_account(@status.actor),
      content: StrictHtmlSanitizer.sanitize(@status.content),
      created_at: (@status.edited_at || @status.published_at).iso8601,
      emojis: serialized_emojis(@status),
      media_attachments: @status.ordered_media_attachments.filter_map { |media| serialize_single_media_attachment(media) },
      poll: serialize_poll(@status),
      sensitive: @status.sensitive || false,
      spoiler_text: @status.summary || ''
    }
  end

  def build_edit_version(edit)
    {
      account: serialized_account(@status.actor),
      content: StrictHtmlSanitizer.sanitize(edit.content),
      created_at: edit.created_at.iso8601,
      emojis: serialized_emojis(edit),
      media_attachments: serialized_edit_media(edit),
      poll: build_poll_from_edit_options(edit),
      sensitive: edit.sensitive || false,
      spoiler_text: edit.summary || ''
    }
  end

  # 編集履歴の添付。代替テキストはその時点のものを返す
  def serialized_edit_media(edit)
    edit.media_with_descriptions.filter_map do |media, description|
      serialize_single_media_attachment(media)&.merge(description: description.to_s)
    end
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
