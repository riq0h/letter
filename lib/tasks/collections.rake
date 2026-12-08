# frozen_string_literal: true

namespace :collections do
  desc 'コレクションを保存していない同意について、コレクションを取得して保存する(DRY_RUN=1 なら数えるだけ)'
  task backfill: :environment do
    dry_run = ENV['DRY_RUN'].present?
    count = FeatureAuthorization.backfill_collections(dry_run: dry_run)
    puts dry_run ? "コレクションを保存していない同意: #{count}件(取得していません)" : "保存したコレクション: #{count}件"
  end
end
