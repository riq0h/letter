# frozen_string_literal: true

namespace :actors do
  desc '保存済みの文書から、他サーバのアカウントのアバター・ヘッダーの説明を読んで保存する(DRY_RUN=1 なら数えるだけ)'
  task backfill_image_descriptions: :environment do
    dry_run = ENV['DRY_RUN'].present?
    found = RemoteActorRecorder.backfill_image_descriptions(dry_run: dry_run)
    puts "説明の見つかったアカウント: #{found}件#{'(保存していません)' if dry_run}"
  end
end
