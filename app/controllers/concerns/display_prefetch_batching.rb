# frozen_string_literal: true

# 応答を作るあいだに頼まれた先回りのジョブ(DisplayPrefetch)を、応答を作り終えてからまとめて積む。
# 描画(暗黙の描画・render json:)は around_action の中で済むので、応答に出たアバターや絵文字の分がすべて入る。
# ほかのコールバックで作るアカウントや絵文字も入るように、クラスの本体の先頭で include して一番外側にする
module DisplayPrefetchBatching
  extend ActiveSupport::Concern

  included do
    around_action :batch_display_prefetches
  end

  private

  def batch_display_prefetches(&)
    DisplayPrefetch.batch(&)
  end
end
