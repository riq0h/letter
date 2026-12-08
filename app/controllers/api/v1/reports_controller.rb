# frozen_string_literal: true

module Api
  module V1
    # 他サーバのアカウントを、そのサーバの管理者へ通報する(MastodonのReportServiceの転送の部分)。
    # letterには通報を受けて裁く仕組みが無いので、相手のサーバへの転送(forward)を選んだときだけ受け付け、
    # Flagを送る。通報はこのサーバには残さない。
    # Mastodonは代表のアカウント(インスタンスアクター)の名前で送り通報者を隠すが、letterには無いので、
    # 通報した所有者のアカウントで署名して送る
    class ReportsController < Api::BaseController
      include AccountSerializer

      before_action -> { doorkeeper_authorize! :write, :'write:reports' }
      before_action :require_user!

      # 種類(MastodonのReport.categories)
      CATEGORIES = %w[other spam legal violation].freeze
      # Mastodon(Report::COMMENT_SIZE_LIMIT の1,000文字)の2倍。受け取る側のMastodonは5,000文字まで残す
      COMMENT_SIZE_LIMIT = 2_000

      # POST /api/v1/reports
      def create
        target = Actor.find(report_params[:account_id])
        return render_invalid_action('自分のアカウントは通報できません') if target == current_user
        return render_invalid_action('このサーバのアカウントは通報できません') if target.local?
        raise ActiveRecord::RecordNotFound if target.suspended?
        return render_forward_required(target) unless forward_to_origin?(target)

        statuses = reported_statuses(target)
        return render_error('選んだ投稿が見つかりません', :not_found) unless statuses
        # letterにはコレクションが無いので、選べるものは無い(Mastodonは見つからなければ404)
        return render_error('選んだコレクションが見つかりません', :not_found) if report_params[:collection_ids].present?

        error = validation_error
        return render_invalid_action(error) if error

        id = Letter::Snowflake.generate.to_s
        SendFlagJob.perform_later(build_flag(id, target, statuses), current_user.id, target.id)

        render json: report_json(id, target, statuses)
      end

      private

      def report_params
        @report_params ||= params.permit(:account_id, :comment, :category, :forward,
                                         forward_to_domains: [], status_ids: [], collection_ids: [], rule_ids: [])
      end

      def comment
        report_params[:comment].to_s
      end

      # 規則を選んだら規則違反(Mastodonと同じ)
      def category
        report_params[:rule_ids].present? ? 'violation' : report_params[:category].presence || 'other'
      end

      # 相手のサーバへ送るか。転送先のドメイン(forward_to_domains)を指定されたら、相手のドメインが
      # 含まれるときだけ(MastodonのReportService#forward_to_origin? と同じ)
      def forward_to_origin?(target)
        return false unless truthy_param?(:forward)

        domains = report_params[:forward_to_domains]
        return true if domains.nil?

        domains.map { |domain| DomainBlock.normalize_domain_name(domain) }
               .include?(DomainBlock.normalize_domain_name(target.domain))
      end

      def render_forward_required(target)
        render_invalid_action("#{target.domain} への転送を選んでください。letterは通報を受け付けず、" \
                              '転送を選んだときだけ相手のサーバの管理者へ送ります')
      end

      # 選んだ投稿(IDの文字列 => 投稿かブースト。選んだ順)。相手の投稿とブーストでなければならず、
      # 1つでも見つからなければnil(Mastodonは404。AccountStatusesFilterがブーストも本人の投稿として含める)
      def reported_statuses(target)
        ids = Array(report_params[:status_ids]).compact_blank.map(&:to_s).uniq
        return {} if ids.empty?

        statuses = target.objects.where(object_type: ActivityPubObject::LAST_STATUS_TYPES, id: ids)
                         .index_by { |status| status.id.to_s }
        reblogs = reported_reblogs(target, ids - statuses.keys)
        found = ids.index_with { |id| statuses[id] || reblogs[id] }
        found.values.all? ? found : nil
      end

      # ブーストは、作成時刻とidから作るIDで見せている(Reblog#timeline_id)。その時刻のあたりから探す
      def reported_reblogs(target, ids)
        ids.grep(/\A\d{1,19}\z/).each_with_object({}) do |id, found|
          time = IdPagination.id_time(id)
          window = (time - IdPagination::REBLOG_TIME_SLACK)..(time + IdPagination::REBLOG_TIME_SLACK)
          reblog = target.reblogs.where(created_at: window).find { |candidate| candidate.timeline_id == id }
          found[id] = reblog if reblog
        end
      end

      def validation_error
        return '通報の種類が正しくありません' unless CATEGORIES.include?(category)
        # Mastodonは、選んだ規則がサーバの規則に無ければ断る。letterには規則が無い
        return 'このサーバには規則が無いため、規則違反は選べません' if category == 'violation'

        "コメントは#{COMMENT_SIZE_LIMIT}文字までです" if comment.length > COMMENT_SIZE_LIMIT
      end

      # MastodonのActivityPub::FlagSerializer と同じ形。objectは相手のアカウントと選んだ投稿
      def build_flag(id, target, statuses)
        {
          '@context' => Rails.application.config.activitypub.context_url,
          'id' => "#{Rails.application.config.activitypub.base_url}/#{id}",
          'type' => 'Flag',
          'actor' => current_user.ap_id,
          'content' => comment,
          'object' => [target.ap_id, *statuses.values.map(&:ap_id)]
        }
      end

      # MastodonのREST::ReportSerializer と同じ項目
      def report_json(id, target, statuses)
        {
          id: id,
          action_taken: false,
          action_taken_at: nil,
          category: category,
          comment: comment,
          forwarded: true,
          created_at: Time.current.utc.iso8601(3),
          status_ids: statuses.keys,
          rule_ids: nil,
          collection_ids: [],
          target_account: serialized_account(target)
        }
      end
    end
  end
end
