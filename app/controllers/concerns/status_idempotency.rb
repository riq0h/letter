# frozen_string_literal: true

# 投稿の作成(POST /api/v1/statuses)を、同じ Idempotency-Key で送り直されても1回だけにする
# (Mastodonの PostStatusService の idempotency と同じ)。キーと、作った投稿(予約投稿)を IDEMPOTENCY_TTL のあいだ覚え、
# 同じキーなら作らずに、その投稿を返す。同じキーの作成が並んで届いたら、後のものには503を返す
# (Mastodonの with_redis_lock と同じ)。クライアントが送り直せば、先のものが作った投稿を受け取る
module StatusIdempotency
  extend ActiveSupport::Concern

  # Mastodonは1時間。その2倍
  IDEMPOTENCY_TTL = 2.hours
  # 作成の途中を示す印の期限。作成が異常に終わって印が残っても、この時間で消える
  IDEMPOTENCY_LOCK_TTL = 1.minute

  private

  def with_status_idempotency
    key = request.headers['Idempotency-Key'].presence
    return yield unless key && current_user

    cache_key = "idempotency:status:#{current_user.id}:#{Digest::SHA256.hexdigest(key)}"
    duplicate = Rails.cache.read(cache_key)
    return render_idempotent_duplicate(duplicate) if duplicate

    lock_key = "#{cache_key}:lock"
    return render_status_creation_in_progress unless Rails.cache.write(lock_key, true, unless_exist: true, expires_in: IDEMPOTENCY_LOCK_TTL)

    begin
      # 上で確かめてから印を置くまでに、先の要求が作り終えて印を消していることがある。
      # 印を置いた後にもう一度確かめ、2件目を作らない(Mastodonの with_idempotency もロックの中で確かめる)
      duplicate = Rails.cache.read(cache_key)
      return render_idempotent_duplicate(duplicate) if duplicate

      yield
      created = idempotent_created_record
      Rails.cache.write(cache_key, created, expires_in: IDEMPOTENCY_TTL) if created
    ensure
      Rails.cache.delete(lock_key)
    end
  end

  # この要求で作った投稿か予約投稿。[種類, ID]
  def idempotent_created_record
    return unless response.successful?

    if @scheduled_status&.persisted?
      ['scheduled', @scheduled_status.id]
    elsif @status&.persisted?
      ['status', @status.id]
    end
  end

  # 先に作った投稿を返す。その後に消していれば404(Mastodonと同じ)
  def render_idempotent_duplicate((type, id))
    if type == 'scheduled'
      scheduled_status = current_user.scheduled_statuses.find_by(id: id)
      return render_not_found('Scheduled status') unless scheduled_status

      render json: serialized_scheduled_status(scheduled_status)
    else
      status = ActivityPubObject.find_by(id: id, actor_id: current_user.id)
      return render_not_found('Status') unless status

      render json: serialized_status(status)
    end
  end

  def render_status_creation_in_progress
    render json: { error: 'There was a temporary problem serving your request, please try again' }, status: :service_unavailable
  end
end
