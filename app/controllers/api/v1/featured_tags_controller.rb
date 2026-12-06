# frozen_string_literal: true

module Api
  module V1
    class FeaturedTagsController < Api::BaseController
      include TagSerializer
      include FeaturedTagSerializer

      before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: %i[index suggestions]
      before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: %i[index suggestions]
      before_action :require_user!
      before_action :set_featured_tag, only: [:destroy]

      # GET /api/v1/featured_tags
      def index
        featured_tags = current_user.featured_tags.includes(:tag).recent
        render json: featured_tags.map { |featured_tag| serialized_featured_tag(featured_tag) }
      end

      # POST /api/v1/featured_tags
      def create
        # 名前は前後の空白と先頭の # を外し、ハッシュタグの規則で確かめる(Mastodonの FeaturedTag と同じ)。
        # 全角の文字は、投稿のタグと同じく正規化した名前のタグに当てる
        name = params[:name].to_s.strip.sub(/\A[#＃]/, '')
        return render_validation_failed('Tag name is required') if name.blank?

        tag = Tag::HASHTAG_NAME_RE.match?(name) && (Tag.find_normalized(name) || Tag.find_or_create_by_display_name(name))
        # タグの名前にならないもの(数字だけ・記号を含むものなど)は作れない(Mastodonと同じく422)
        return render_validation_failed('Validation failed: Name is invalid') unless tag

        # 既にfeaturedされているかチェック
        existing_featured_tag = current_user.featured_tags.find_by(tag: tag)
        return render json: serialized_featured_tag(existing_featured_tag) if existing_featured_tag

        # Featured tagを作成
        featured_tag = current_user.featured_tags.build(tag: tag)

        if featured_tag.save
          # 既存の投稿でこのタグを使っている数を数える
          featured_tag.reset_data!
          render json: serialized_featured_tag(featured_tag)
        else
          render_validation_error(featured_tag)
        end
      end

      # DELETE /api/v1/featured_tags/:id
      def destroy
        @featured_tag.destroy
        render json: {}
      end

      # GET /api/v1/featured_tags/suggestions
      def suggestions
        # 最近使用したタグから最大10個を提案
        recent_tags = Tag.joins(:object_tags)
                         .joins('JOIN objects ON object_tags.object_id = objects.id')
                         .where(objects: { actor: current_user })
                         .where.not(id: current_user.featured_tags.select(:tag_id))
                         .group('tags.id')
                         .order('MAX(object_tags.created_at) DESC')
                         .limit(10)

        render json: recent_tags.map { |tag| serialized_tag(tag, include_history: false) }
      end

      private

      def set_featured_tag
        @featured_tag = current_user.featured_tags.find(params[:id])
      end
    end
  end
end
